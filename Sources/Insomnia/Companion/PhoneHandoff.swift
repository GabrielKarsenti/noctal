import Foundation

/// An iPhone this Mac already trusts and can reach over Xcode's encrypted device link.
struct TrustedPhone: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Gives a pairing to a trusted iPhone directly, so nobody has to type the code.
/// The phone is always named and picked by the user: a Mac can trust other people's phones too.
enum PhoneHandoff {
    static let app = "local.noctal.phone"

    enum Failure: Error, LocalizedError {
        case noTools, notDelivered
        var errorDescription: String? {
            switch self {
            case .noTools: "Pairing without a code needs Xcode on this Mac. Use the pairing code instead."
            case .notDelivered: "The pairing didn’t reach your iPhone. Unlock it, check that Noctal is installed, and try again."
            }
        }
    }

    private struct List: Decodable {
        struct Hardware: Decodable { let platform, reality, deviceType: String? }
        struct Connection: Decodable { let pairingState, tunnelState: String? }
        struct Properties: Decodable { let name: String? }
        struct Device: Decodable {
            let identifier: String
            let hardwareProperties: Hardware?
            let connectionProperties: Connection?
            let deviceProperties: Properties?
        }
        struct Payload: Decodable { let devices: [Device] }
        let result: Payload
    }

    static func phones(in list: Data) throws -> [TrustedPhone] {
        try JSONDecoder().decode(List.self, from: list).result.devices.compactMap { device in
            guard UUID(uuidString: device.identifier) != nil, let name = device.deviceProperties?.name,
                  device.hardwareProperties?.reality == "physical", device.hardwareProperties?.deviceType == "iPhone",
                  device.connectionProperties?.pairingState == "paired",
                  ["connected", "connecting", "disconnected"].contains(device.connectionProperties?.tunnelState)
            else { return nil }
            return TrustedPhone(id: device.identifier, name: name)
        }
    }

    static func reachable() async -> [TrustedPhone] {
        guard let folder = try? scratch() else { return [] }
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "devices.json")
        guard (try? await devicectl(["list", "devices", "--json-output", file.path], timeout: 20)) == true,
              let data = try? Data(contentsOf: file) else { return [] }
        return (try? phones(in: data)) ?? []
    }

    /// Returns whether Noctal could also be opened. A locked phone takes the pairing the next time it is.
    static func deliver(_ pair: PhonePair, to phone: TrustedPhone) async throws -> Bool {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The key goes in a private file, never in a command's arguments, where other processes could read it.
        let file = folder.appending(path: PhonePair.handoffName)
        guard FileManager.default.createFile(atPath: file.path, contents: Data(pair.code.utf8),
                                             attributes: [.posixPermissions: 0o600]) else { throw Failure.notDelivered }
        guard try await devicectl(["device", "copy", "to", "--device", phone.id, "--source", file.path,
                                   "--domain-type", "appDataContainer", "--domain-identifier", app,
                                   "--destination", PhonePair.handoffPath], timeout: 45) else { throw Failure.notDelivered }
        let opened = try? await devicectl(["device", "process", "launch", "--device", phone.id,
                                           "--terminate-existing", app], timeout: 30)
        return opened == true
    }

    private static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noctal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    private static func devicectl(_ arguments: [String], timeout: TimeInterval) async throws -> Bool {
        // Without Xcode selected, `xcrun` would offer to install developer tools.
        guard let tools = try? await CancellableCommand().run("/usr/bin/xcode-select", ["-p"], timeout: 5), tools.succeeded
        else { throw Failure.noTools }
        return try await CancellableCommand().run("/usr/bin/xcrun", ["devicectl"] + arguments, timeout: timeout).succeeded
    }
}
