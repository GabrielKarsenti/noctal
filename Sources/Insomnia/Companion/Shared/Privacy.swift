import CryptoKit
import Foundation
import Security

struct PhonePair: Sendable {
    private let bytes: Data
    private static let prefix = "INSOMNIA1-"
    static let service = "_insomnia-feed._tcp"
    static let fileName = "Mac.insomnia"
    static let maxSize = 384 * 1024
    /// Where a trusted Mac leaves the pairing inside the phone app's own container.
    /// Caches stay out of backups. The phone deletes the file once it has read it.
    static let handoffName = "pairing.handoff"
    static let handoffPath = "Library/Caches/" + handoffName
    static func random() -> PhonePair {
        SymmetricKey(size: .bits256).withUnsafeBytes { PhonePair(bytes: Data($0)) }
    }
    private init(bytes: Data) { self.bytes = bytes }

    init(code: String) throws {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix(Self.prefix), code.utf8.count < 80,
              let bytes = Data(base64Encoded: String(code.dropFirst(Self.prefix.count))), bytes.count == 32 else {
            throw LinkError.badCode
        }
        self.bytes = bytes
    }
    var code: String { Self.prefix + bytes.base64EncodedString() }
    var identifier: String { SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined() }
    var shortID: String { identifier.prefix(6).uppercased() }
    var serviceName: String { "Insomnia-" + identifier }
    func key(_ purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes),
            salt: Data("Insomnia v1".utf8), info: Data(purpose.utf8), outputByteCount: 32)
    }

    func sealCache(_ data: Data) throws -> Data {
        guard data.count <= 1_000_000,
              let sealed = try AES.GCM.seal(data, using: key("phone-cache")).combined else { throw LinkError.tooLarge }
        return sealed
    }
    func unpackCache(_ data: Data) throws -> Data {
        guard data.count <= 1_000_032 else { throw LinkError.tooLarge }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key("phone-cache"))
    }

    func proof(_ challenge: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge, using: key("phone-proof")))
    }
    func accepts(_ proof: Data, for challenge: Data) -> Bool {
        challenge.count == 32 && proof.count == 32 &&
            HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: challenge, using: key("phone-proof"))
    }
    func seal(_ report: MonitorSnapshot, challenge: Data? = nil) throws -> Data {
        let plain = try JSONEncoder().encode(report.checked(at: Date()))
        let box = try AES.GCM.seal(plain, using: key(challenge == nil ? "folder" : "wifi"),
                                   authenticating: challenge ?? Data())
        guard let bytes = box.combined, bytes.count <= Self.maxSize else { throw LinkError.tooLarge }
        return bytes
    }
    func open(_ bytes: Data, challenge: Data? = nil, now: Date = Date()) throws -> MonitorSnapshot {
        guard bytes.count <= Self.maxSize else { throw LinkError.tooLarge }
        let plain: Data
        do {
            plain = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes),
                                     using: key(challenge == nil ? "folder" : "wifi"),
                                     authenticating: challenge ?? Data())
        } catch { throw LinkError.wrongMac }
        return try JSONDecoder().decode(MonitorSnapshot.self, from: plain).checked(at: now)
    }
}

/// Neither platform puts the pairing code in preferences or the shared folder.
enum PairStore {
    private static var query: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.noctal.phone",
         kSecAttrAccount as String: "paired-monitor-v1",
         kSecAttrSynchronizable as String: false]
    }
    static func load() throws -> PhonePair? {
        var args = query
        args[kSecReturnData as String] = true
        args[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(args as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data,
              let string = String(data: bytes, encoding: .utf8) else { throw LinkError.storage }
        return try PhonePair(code: string)
    }
    static func store(_ pair: PhonePair) throws {
        let value: [String: Any] = [
            kSecValueData as String: Data(pair.code.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let update = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if update == errSecItemNotFound {
            let args = query.merging(value) { _, b in b }
            guard SecItemAdd(args as CFDictionary, nil) == errSecSuccess else { throw LinkError.storage }
        } else if update != errSecSuccess { throw LinkError.storage }
    }
    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LinkError.storage }
    }
}

enum SnapshotFolder {
    static func read(in directory: URL) throws -> Data {
        let file = directory.appendingPathComponent(PhonePair.fileName)
        if FileManager.default.isUbiquitousItem(at: file) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        }
        var failure: NSError?
        var result: Result<Data,Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &failure) { url in
            result = Result {
                let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
                guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw LinkError.cannotOpen }
                guard let count = properties.fileSize, count <= PhonePair.maxSize else { throw LinkError.tooLarge }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                return try handle.read(upToCount: PhonePair.maxSize + 1) ?? Data()
            }
        }
        guard failure == nil, let result else { throw LinkError.cannotOpen }
        return try result.get()
    }

    #if os(macOS)
    static func write(_ data: Data, in directory: URL) throws {
        let file = directory.appendingPathComponent(PhonePair.fileName)
        guard data.count <= PhonePair.maxSize, !data.isEmpty else { throw LinkError.tooLarge }
        var error: NSError?
        var operation: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &error) { path in
            do {
                if FileManager.default.fileExists(atPath: path.path) {
                    let values = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { throw LinkError.cannotOpen }
                }
                try data.write(to: path, options: .atomic)
            } catch { operation = error }
        }
        if error != nil || operation != nil { throw LinkError.cannotOpen }
    }
    #endif
}

// An encrypted four-byte request fits the existing 32-byte proof slot.
// Older clients retain read access. Control replies bind both the server's
// one-use challenge and the client's randomly sealed request.
struct PhoneRequest: Sendable, Equatable, Codable {
    /// `sleep` turns Noctal off and puts the Mac to sleep. Macs that take it offer settings.
    enum Action: UInt8, Sendable, Codable { case refresh = 1, turnOn, turnOff, threshold, saveRule, sleep }
    let action: Action
    let target: Int?
    private let flags: UInt8
    private let previous: UInt8
    private var expected: MacRule?
    var policy: StopPolicy? = nil
    var extended: Bool { expected != nil }
    static let maxPacket = 4096

    init(_ action: Action, rule: MacRule, target: Int? = nil) {
        self.action = action
        self.target = target
        flags = (rule.enabled ? 1 : 0) | (rule.requiresIdle ? 2 : 0) | (rule.leaseEnd == nil ? 0 : 4)
        previous = UInt8(exactly: rule.remaining ?? 255) ?? 255
    }
    init(control action: Action, rule: MacRule, policy: StopPolicy? = nil) {
        self.init(action, rule: rule)
        self.expected = rule
        self.policy = policy
    }
    func matches(_ rule: MacRule) -> Bool {
        if action == .refresh { return true }
        if let expected { return expected == rule }
        return rule.policy == nil && self == Self(action, rule: rule, target: target)
    }
    fileprivate func validateExtended() throws {
        guard extended, target == nil, action != .threshold,
              action == .saveRule ? policy != nil : policy == nil else { throw LinkError.badRecord }
    }
    fileprivate var encoded: Data {
        get throws {
            guard !extended, action != .saveRule, action != .sleep, action == .threshold ? (0...99).contains(target ?? -1) : target == nil else { throw LinkError.badRecord }
            return Data([action.rawValue, flags, previous, UInt8(target ?? 255)])
        }
    }
    fileprivate init(bytes: Data) throws {
        let b = Array(bytes)
        guard b.count == 4, let kind = Action(rawValue: b[0]), b[1] < 8,
              b[2] < 100 || b[2] == 255 else { throw LinkError.badRecord }
        action = kind
        flags = b[1]
        previous = b[2]
        target = b[3] == 255 ? nil : Int(b[3])
        _ = try encoded
    }
}

extension PhonePair {
    func request(_ command: PhoneRequest, challenge: Data) throws -> Data {
        guard challenge.count == 32,
              let packet = try AES.GCM.seal(command.encoded, using: key("phone-control-v1"),
                                            authenticating: challenge).combined else { throw LinkError.badRecord }
        return packet
    }
    func decodeRequest(_ packet: Data, challenge: Data) throws -> PhoneRequest {
        guard packet.count == 32, challenge.count == 32 else { throw LinkError.badRecord }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: packet),
                                    using: key("phone-control-v1"), authenticating: challenge)
        return try PhoneRequest(bytes: data)
    }
}

// Extended controls keep the original proof slot and pairing. A distinct
// authenticated marker announces a bounded encrypted request.
extension PhonePair {
    func controlMarker(for challenge: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge, using: key("phone-control-frame")))
    }

    func acceptsControlMarker(_ marker: Data, for challenge: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(marker, authenticating: challenge,
                                               using: key("phone-control-frame"))
    }

    func sealControl(_ request: PhoneRequest, challenge: Data) throws -> Data {
        try request.validateExtended()
        let plain = try JSONEncoder().encode(request)
        guard let packet = try AES.GCM.seal(plain, using: key("phone-control-v2"),
                                            authenticating: challenge).combined,
              packet.count <= PhoneRequest.maxPacket else { throw LinkError.tooLarge }
        return packet
    }

    func openControl(_ packet: Data, challenge: Data) throws -> PhoneRequest {
        guard packet.count <= PhoneRequest.maxPacket else { throw LinkError.tooLarge }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: packet),
                                    using: key("phone-control-v2"), authenticating: challenge)
        let request = try JSONDecoder().decode(PhoneRequest.self, from: data)
        try request.validateExtended()
        return request
    }
}

// Requests with their own format each have a marker for the proof slot and
// their own keys. The marker is as unguessable as the proof itself.
extension PhonePair {
    func marker(_ frame: String, for challenge: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge, using: key(frame)))
    }
    func accepts(_ marker: Data, as frame: String, for challenge: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(marker, authenticating: challenge, using: key(frame))
    }

    func seal(_ value: some Encodable, as purpose: String, challenge: Data, limit: Int) throws -> Data {
        guard let packet = try AES.GCM.seal(JSONEncoder().encode(value), using: key(purpose), authenticating: challenge).combined,
              packet.count <= limit else { throw LinkError.tooLarge }
        return packet
    }
    func open<Value: Decodable>(_ packet: Data, as purpose: String, challenge: Data) throws -> Value {
        try JSONDecoder().decode(Value.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: packet), using: key(purpose), authenticating: challenge))
    }
}
