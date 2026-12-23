import Foundation
import CryptoKit
@preconcurrency import Network

/// One authenticated request per connection. No commands from file snapshots.
/// Bonjour publishes a random identifier, never a name, title, or pairing code.
private enum Packet {
    static func send(_ data: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
    static func read(_ count: Int, from connection: NWConnection) async throws -> Data {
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
    static func length(_ data: Data) -> Data {
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
    }
    static func count(from connection: NWConnection) async throws -> Int {
        try await read(4, from: connection).reduce(0) { ($0 << 8) | Int($1) }
    }
    static func timeout(_ connection: NWConnection) -> Task<Void,Never> {
        Task {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            connection.cancel()
        }
    }
    static func parameters() -> NWParameters {
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        params.prohibitedInterfaceTypes = [.cellular]
        return params
    }
}

@MainActor
final class FeedListener {
    private var listener: NWListener?
    private var clients: [UUID:NWConnection] = [:]
    private var generation = UUID()
    private(set) var port: NWEndpoint.Port?
    var snapshot: MonitorSnapshot?
    var currentSnapshot: (@MainActor () -> MonitorSnapshot?)?
    var handle: (@MainActor (PhoneRequest) async throws -> MonitorSnapshot)?
    var report: ((String) -> Void)?

    func start(pair: PhonePair, advertise: Bool = true) throws {
        stop()
        let token = generation
        let params = Packet.parameters()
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
                await self.serve(connection, pair: pair, token: token)
            }
        }
        server.start(queue: .global(qos: .utility))
    }
    func stop() {
        generation = UUID()
        listener?.cancel()
        listener = nil
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
        port = nil
        snapshot = nil
    }
    private func serve(_ client: NWConnection, pair: PhonePair, token: UUID) async {
        let id = UUID()
        clients[id] = client
        let deadline = Packet.timeout(client)
        defer {
            deadline.cancel()
            clients[id] = nil
            client.cancel()
        }
        client.start(queue: .global(qos: .utility))
        do {
            let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try await Packet.send(challenge, to: client)
            let proof = try await Packet.read(32, from: client)
            guard token == generation, clients[id] != nil else { return }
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
                    let body = try await Packet.read(count, from: client)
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
            try await Packet.send(Packet.length(sealed) + sealed, to: client)
            #if os(macOS)
            if token == generation { report?("Connected · Last update sent to iPhone") }
            #endif
        } catch {
            // Incomplete connections and non-paired clients never receive report data.
        }
    }
}

enum LiveLink {
    static func receive(pair: PhonePair, from endpoint: NWEndpoint, request: PhoneRequest? = nil) async throws -> MonitorSnapshot {
        let client = NWConnection(to: endpoint, using: Packet.parameters())
        let deadline = Packet.timeout(client)
        defer {
            deadline.cancel()
            client.cancel()
        }
        return try await withTaskCancellationHandler {
            client.start(queue: .global(qos: .userInitiated))
            let challenge = try await Packet.read(32, from: client)
            let binding: Data
            if let request, request.extended {
                let packet = try pair.sealControl(request, challenge: challenge)
                try await Packet.send(pair.controlMarker(for: challenge) + Packet.length(packet) + packet, to: client)
                binding = challenge + packet
            } else {
                let packet = try request.map { try pair.request($0, challenge: challenge) } ?? pair.proof(challenge)
                try await Packet.send(packet, to: client)
                binding = request == nil ? challenge : challenge + packet
            }
            let count = try await Packet.count(from: client)
            let body = try await Packet.read(count, from: client)
            try Task.checkCancellation()
            let report = try pair.open(body, challenge: binding)
            guard report.isCurrent(at: Date()) else { throw LinkError.expired }
            return report
        } onCancel: {
            client.cancel()
        }
    }

    #if os(iOS)
    static func find(_ pair: PhonePair) async throws -> NWEndpoint {
        let browser = NWBrowser(for: .bonjour(type: PhonePair.service, domain: nil), using: Packet.parameters())
        let events = AsyncStream<NWEndpoint> { stream in
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: stream.finish()
                default: break
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                for item in results {
                    if case let .service(name, _, _, _) = item.endpoint, name == pair.serviceName {
                        stream.yield(item.endpoint)
                        stream.finish()
                        return
                    }
                }
            }
        }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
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
