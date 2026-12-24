import Foundation
import CryptoKit
@preconcurrency import Network

/// One authenticated request per connection. No commands from file snapshots.
/// Bonjour publishes a random identifier, never a name, title, or pairing code.
private enum Packet {
    static func length(_ data: Data) -> Data {
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
    }
    static func count(from stream: some LinkStream) async throws -> Int {
        try await stream.read(4).reduce(0) { ($0 << 8) | Int($1) }
    }
    static func timeout(_ stream: some LinkStream, seconds: Double) -> Task<Void,Never> {
        Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            stream.cancel()
        }
    }
    /// `nearby` adds Apple's device-to-device Wi-Fi, which needs no router and no internet.
    static func parameters(nearby: Bool = false) -> NWParameters {
        let params = NWParameters.tcp
        params.includePeerToPeer = nearby
        params.prohibitedInterfaceTypes = [.cellular]
        return params
    }
}

extension NWInterface {
    /// Straight between two Apple devices, without a network in between.
    var isDeviceToDevice: Bool { name.hasPrefix("awdl") }
}

/// A connection on the local network, or straight between two devices close to each other.
struct WifiStream: LinkStream {
    fileprivate let connection: NWConnection

    fileprivate init(_ connection: NWConnection, qos: DispatchQoS.QoSClass) {
        self.connection = connection
        connection.start(queue: .global(qos: qos))
    }
    init(to endpoint: NWEndpoint, nearby: Bool = false) {
        self.init(NWConnection(to: endpoint, using: Packet.parameters(nearby: nearby)), qos: .userInitiated)
    }

    /// Whether the other device came in without a network in between.
    var isDeviceToDevice: Bool {
        guard case let .hostPort(.ipv6(address), _) = connection.endpoint else { return false }
        return address.interface?.isDeviceToDevice == true
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
    func read(_ count: Int) async throws -> Data {
        guard (1...PhonePair.maxSize).contains(count) else { throw LinkError.tooLarge }
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                guard let data, data.count == count, error == nil else {
                    continuation.resume(throwing: LinkError.unavailable)
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }
    func cancel() { connection.cancel() }
}

@MainActor
final class FeedListener {
    private var listener: NWListener?
    private var clients: [UUID:any LinkStream] = [:]
    private var pair: PhonePair?
    private var generation = UUID()
    private(set) var port: NWEndpoint.Port?
    var snapshot: MonitorSnapshot?
    var currentSnapshot: (@MainActor () -> MonitorSnapshot?)?
    var handle: (@MainActor (PhoneRequest) async throws -> MonitorSnapshot)?
    var handleChat: (@MainActor (ChatRequest) async -> ChatReply)?
    var handleSettings: (@MainActor (SettingsRequest) async -> SettingsReply?)?
    var report: ((String) -> Void)?

    func start(pair: PhonePair, advertise: Bool = true) throws {
        stop()
        self.pair = pair
        let token = generation
        let params = Packet.parameters(nearby: advertise)
        if !advertise { params.requiredInterfaceType = .loopback }
        let server = try NWListener(using: params, on: .any)
        if advertise { server.service = .init(name: pair.serviceName, type: PhonePair.service) }
        listener = server
        server.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, token == self.generation else { return }
                switch state {
                case .ready:
                    self.port = self.listener?.port
                    self.report?("Available on this network")
                case .waiting: self.report?("Waiting for local network access")
                case .failed: self.report?("Network unavailable. Check Local Network access.")
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                guard let self, token == self.generation, self.clients.count < 6 else {
                    connection.cancel()
                    return
                }
                let stream = WifiStream(connection, qos: .utility)
                await self.serve(stream, pair: pair, token: token, seconds: 6, nearby: stream.isDeviceToDevice)
            }
        }
        server.start(queue: .global(qos: .utility))
    }
    /// Serves a phone that came through the relay exactly like one on Wi-Fi.
    func accept(_ stream: some LinkStream) {
        guard let pair, clients.count < 6 else { return stream.cancel() }
        let token = generation
        Task { await serve(stream, pair: pair, token: token, seconds: 12) }
    }
    func stop() {
        generation = UUID()
        pair = nil
        listener?.cancel()
        listener = nil
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
        port = nil
        snapshot = nil
    }
    private func serve(_ client: some LinkStream, pair: PhonePair, token: UUID, seconds: Double, nearby: Bool = false) async {
        let id = UUID()
        clients[id] = client
        let deadline = Packet.timeout(client, seconds: seconds)
        defer {
            deadline.cancel()
            clients[id] = nil
            client.cancel()
        }
        do {
            let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try await client.send(challenge)
            let proof = try await client.read(32)
            guard token == generation, clients[id] != nil else { return }
            let chat = pair.acceptsChatMarker(proof, for: challenge)
            if chat || pair.acceptsSettingsMarker(proof, for: challenge) {
                let count = try await Packet.count(from: client)
                guard count <= (chat ? ChatRequest.maxPacket : SettingsRequest.maxPacket) else { return }
                let body = try await client.read(count)
                guard token == generation, clients[id] != nil else { return }
                let sealed: Data
                if chat {
                    guard let handleChat else { return }
                    sealed = try await pair.sealChat(handleChat(pair.openChat(body, challenge: challenge)), challenge: challenge + body)
                } else {
                    guard let reply = try await handleSettings?(pair.openSettings(body, challenge: challenge)) else { return }
                    sealed = try pair.sealSettings(reply, challenge: challenge + body)
                }
                guard token == generation else { return }
                return try await client.send(Packet.length(sealed) + sealed)
            }
            let result: MonitorSnapshot
            var binding = challenge
            if pair.accepts(proof, for: challenge) {
                guard let snapshot = currentSnapshot?() ?? snapshot else { return }
                result = snapshot
            } else {
                let request: PhoneRequest
                if pair.acceptsControlMarker(proof, for: challenge) {
                    let count = try await Packet.count(from: client)
                    guard count <= PhoneRequest.maxPacket else { return }
                    let body = try await client.read(count)
                    request = try pair.openControl(body, challenge: challenge)
                    binding.append(body)
                } else {
                    request = try pair.decodeRequest(proof, challenge: challenge)
                    binding.append(proof)
                }
                guard let handle, token == generation, clients[id] != nil else { return }
                result = try await handle(request)
            }
            guard token == generation, result.isCurrent(at: Date()) else { return }
            let sealed = try pair.seal(result, challenge: binding)
            try await client.send(Packet.length(sealed) + sealed)
            #if os(macOS)
            if token == generation { report?(nearby ? "Connected directly · Last update sent to iPhone" : "Connected · Last update sent to iPhone") }
            #endif
        } catch {
            // Incomplete connections and non-paired clients never receive report data.
        }
    }
}

enum LiveLink {
    static func receive(pair: PhonePair, from endpoint: NWEndpoint, request: PhoneRequest? = nil) async throws -> MonitorSnapshot {
        try await receive(pair: pair, over: WifiStream(to: endpoint), request: request, seconds: 6)
    }

    static func receive(pair: PhonePair, over client: some LinkStream, request: PhoneRequest? = nil,
                        seconds: Double) async throws -> MonitorSnapshot {
        try await talk(over: client, seconds: seconds) { challenge in
            let binding: Data
            if let request, request.extended {
                let packet = try pair.sealControl(request, challenge: challenge)
                try await client.send(pair.controlMarker(for: challenge) + Packet.length(packet) + packet)
                binding = challenge + packet
            } else {
                let packet = try request.map { try pair.request($0, challenge: challenge) } ?? pair.proof(challenge)
                try await client.send(packet)
                binding = request == nil ? challenge : challenge + packet
            }
            let body = try await client.read(Packet.count(from: client))
            try Task.checkCancellation()
            let report = try pair.open(body, challenge: binding)
            guard report.isCurrent(at: Date()) else { throw LinkError.expired }
            return report
        }
    }

    static func ask(_ request: ChatRequest, pair: PhonePair, over client: some LinkStream, seconds: Double) async throws -> ChatReply {
        try await talk(over: client, seconds: seconds) { challenge in
            let packet = try pair.sealChat(request, challenge: challenge)
            let reply = try await answer(to: pair.chatMarker(for: challenge), packet, over: client, limit: ChatReply.maxPacket)
            return try pair.openReply(reply, challenge: challenge + packet)
        }
    }

    static func settings(_ request: SettingsRequest, pair: PhonePair, over client: some LinkStream, seconds: Double) async throws -> SettingsReply {
        try await talk(over: client, seconds: seconds) { challenge in
            let packet = try pair.sealSettings(request, challenge: challenge)
            let reply = try await answer(to: pair.settingsMarker(for: challenge), packet, over: client, limit: SettingsReply.maxPacket)
            return try pair.openSettingsReply(reply, challenge: challenge + packet)
        }
    }

    private static func answer(to marker: Data, _ packet: Data, over client: some LinkStream, limit: Int) async throws -> Data {
        try await client.send(marker + Packet.length(packet) + packet)
        let count = try await Packet.count(from: client)
        guard count <= limit else { throw LinkError.tooLarge }
        return try await client.read(count)
    }

    /// Waits for the Mac's one-use challenge, then hands over to `body`.
    private static func talk<Answer: Sendable>(over client: some LinkStream, seconds: Double,
                                               _ body: (Data) async throws -> Answer) async throws -> Answer {
        let deadline = Packet.timeout(client, seconds: seconds)
        defer {
            deadline.cancel()
            client.cancel()
        }
        return try await withTaskCancellationHandler {
            try await body(client.read(32))
        } onCancel: {
            client.cancel()
        }
    }

    #if os(iOS)
    /// `nearby` also looks for a Mac within reach that shares no network with this phone.
    /// `only` leaves out a Mac that is on the same network.
    static func find(_ pair: PhonePair, nearby: Bool = false, only: Bool = false) async throws -> NWEndpoint {
        let browser = NWBrowser(for: .bonjour(type: PhonePair.service, domain: nil), using: Packet.parameters(nearby: nearby))
        let events = AsyncStream<NWEndpoint> { stream in
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: stream.finish()
                default: break
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                for item in results {
                    if case let .service(name, type, domain, _) = item.endpoint, name == pair.serviceName {
                        let direct = nearby ? item.interfaces.first(where: \.isDeviceToDevice) : nil
                        if only && direct == nil { continue }
                        stream.yield(direct.map { .service(name: name, type: type, domain: domain, interface: $0) } ?? item.endpoint)
                        stream.finish()
                        return
                    }
                }
            }
        }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(nearby ? 10 : 4)) } catch { return }
            browser.cancel()
        }
        defer {
            deadline.cancel()
            browser.cancel()
        }
        browser.start(queue: .global(qos: .utility))
        for await result in events { return result }
        throw LinkError.unavailable
    }
    #endif
}
