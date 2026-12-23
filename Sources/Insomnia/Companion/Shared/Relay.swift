import CryptoKit
import Foundation
import Synchronization

/// Two-way bytes between a paired phone and Mac, over Wi-Fi or the relay.
protocol LinkStream: Sendable {
    func send(_ data: Data) async throws
    func read(_ count: Int) async throws -> Data
    func cancel()
}

/// Where a phone and Mac meet when they aren't on the same network. Both connect
/// out to a Supabase Realtime channel, which passes messages along and stores
/// nothing. The key below only lets a device join a channel, and is meant to be public.
struct RelayHost: Sendable {
    let url: URL
    let key: String

    static let noctal = RelayHost(url: URL(string: "https://jtxmlkcaaqrxfydfhszp.supabase.co")!,
                                  key: "sb_publishable_opazaDeQmuNkXzE-BnIz-A_jdpiu-BM")

    var socket: URL {
        var parts = URLComponents(url: url.appending(path: "realtime/v1/websocket"), resolvingAgainstBaseURL: false)!
        parts.scheme = url.scheme == "http" ? "ws" : "wss"
        parts.queryItems = [.init(name: "apikey", value: key), .init(name: "vsn", value: "1.0.0")]
        return parts.url!
    }

    /// Free projects pause after a quiet week, and only database calls count as use.
    func stayAwake() async {
        var request = URLRequest(url: url.appending(path: "rest/v1/rpc/awake"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        _ = try? await URLSession.shared.data(for: request)
    }
}

extension PhonePair {
    /// Unguessable without the pairing key, and different from the name Bonjour announces.
    var relayTopic: String {
        let name = HMAC<SHA256>.authenticationCode(for: Data("channel".utf8), using: key("relay-topic"))
        return "realtime:noctal-" + name.prefix(20).map { String(format: "%02x", $0) }.joined()
    }
}

/// One conversation inside the relay channel. Long messages travel as numbered parts.
final class RelayStream: LinkStream {
    /// The relay drops messages over 256 KB, and Base64 adds a third.
    static let partSize = 90_000
    private struct State {
        var ready = Data()
        var next: Int
        var early: [Int: (data: Data, last: Bool)] = [:]
        var sent: Int
        /// The other side has nothing more to say.
        var ended = false
        var closed = false
        var waiter: (count: Int, continuation: CheckedContinuation<Data, any Error>)?

        mutating func take(_ count: Int) -> Data {
            defer { ready = Data(ready.dropFirst(count)) }
            return Data(ready.prefix(count))
        }
    }
    private let state: Mutex<State>
    private let push: @Sendable (Int, Data) async throws -> Void
    private let finish: @Sendable (Int) -> Void

    init(expecting next: Int, sending first: Int, push: @escaping @Sendable (Int, Data) async throws -> Void,
         finish: @escaping @Sendable (Int) -> Void) {
        state = Mutex(State(next: next, sent: first))
        self.push = push
        self.finish = finish
    }

    func receive(_ number: Int, _ data: Data, last: Bool = false) {
        typealias Waiter = CheckedContinuation<Data, any Error>
        let (waiter, answer, overflow) = state.withLock { state -> (Waiter?, Result<Data, any Error>, Bool) in
            let failure = Result<Data, any Error>.failure(LinkError.unavailable)
            guard !state.closed, !state.ended, number >= state.next else { return (nil, failure, false) }
            state.early[number] = (data, last)
            while !state.ended, let part = state.early.removeValue(forKey: state.next) {
                state.ready.append(part.data)
                state.next += 1
                state.ended = part.last
            }
            guard state.early.count <= 16, state.ready.count <= PhonePair.maxSize + 65_536 else { return (nil, failure, true) }
            guard let waiter = state.waiter, state.ended || state.ready.count >= waiter.count else { return (nil, failure, false) }
            state.waiter = nil
            return (waiter.continuation, state.ready.count >= waiter.count ? .success(state.take(waiter.count)) : failure, false)
        }
        if overflow { cancel() } else { waiter?.resume(with: answer) }
    }

    func read(_ count: Int) async throws -> Data {
        guard (1...PhonePair.maxSize).contains(count) else { throw LinkError.tooLarge }
        return try await withCheckedThrowingContinuation { continuation in
            let answer = state.withLock { state -> Result<Data, any Error>? in
                if state.closed || state.waiter != nil { return .failure(LinkError.unavailable) }
                if state.ready.count >= count { return .success(state.take(count)) }
                if state.ended { return .failure(LinkError.unavailable) }
                state.waiter = (count, continuation)
                return nil
            }
            if let answer { continuation.resume(with: answer) }
        }
    }

    func send(_ data: Data) async throws {
        var rest = data[...]
        while !rest.isEmpty {
            let part = Data(rest.prefix(Self.partSize))
            rest = rest.dropFirst(Self.partSize)
            let number = try state.withLock { state in
                guard !state.closed else { throw LinkError.unavailable }
                defer { state.sent += 1 }
                return state.sent
            }
            try await push(number, part)
        }
    }

    func cancel() {
        let (first, waiter, sent) = state.withLock { state in
            defer { state.closed = true; state.waiter = nil }
            return (!state.closed, state.waiter?.continuation, state.sent)
        }
        waiter?.resume(throwing: LinkError.unavailable)
        if first { finish(sent) }
    }
}

/// Keeps one connection to the relay. The phone opens streams, the Mac accepts
/// them, and both then speak the same sealed protocol as on Wi-Fi.
actor RelayClient {
    enum Side: String, Sendable { case mac = "m", phone = "p" }

    /// What the relay sees of a message: which conversation, who sent it, its place and sealed bytes.
    /// `e` marks the last part.
    private struct Part: Codable { let s, f: String; let n: Int; let b: String; var e: Bool? = nil }
    private struct Outgoing<Payload: Encodable>: Encodable { let topic, event: String; let payload: Payload; let ref: String; let join_ref: String? }
    private struct Broadcast: Encodable { var type = "broadcast", event = "part"; let payload: Part }
    private struct Join: Encodable {
        struct Config: Encodable {
            var broadcast = ["ack": false, "self": false]
            var presence = ["enabled": false]
            var `private` = false
        }
        var config = Config()
    }
    private struct Incoming: Decodable {
        struct Body: Decodable { let status: String?; let payload: Part? }
        let topic, event: String
        let payload: Body?
        let ref: String?
    }

    private let side: Side
    private let topic: String
    private let relay: RelayHost
    private let network = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private var generation = UUID()
    private var joined = false
    private var joining: Task<Void, any Error>?
    private var streams: [String: RelayStream] = [:]
    private var tasks: [Task<Void, Never>] = []
    private var sends = 1
    private var heartbeatAnswered = true
    private var accept: (@Sendable (RelayStream) -> Void)?
    private var lost: CheckedContinuation<Void, Never>?
    private var pause: Task<Void, Never>?
    private var ended = false

    init(pair: PhonePair, side: Side, relay: RelayHost = .noctal) {
        self.side = side
        self.relay = relay
        topic = pair.relayTopic
    }
    deinit { network.invalidateAndCancel() }

    // MARK: Mac

    /// Stays reachable until `end()`, reconnecting whenever the connection drops.
    func host(status: @escaping @Sendable (Bool) -> Void, accept: @escaping @Sendable (RelayStream) -> Void) async {
        self.accept = accept
        var misses = 0
        while !ended {
            do {
                try await connect()
                misses = 0
                status(true)
                if joined { await withCheckedContinuation { lost = $0 } }
                status(false)
            } catch { misses += 1 }
            guard !ended else { break }
            let delay = min(60, 1 << min(misses, 6))
            pause = Task { try? await Task.sleep(for: .seconds(delay)) }
            await pause?.value
        }
    }
    /// After waking up or changing networks the old connection is usually dead.
    func reconnect() {
        drop()
        pause?.cancel()
    }
    func end() {
        ended = true
        reconnect()
    }

    // MARK: Phone

    func open() async throws -> RelayStream {
        try await connect()
        let id = UUID().uuidString
        let stream = stream(id, expecting: 0, sending: 1)
        // The Mac speaks first, so an empty part tells it someone is here.
        do { try await push(id, 0, Data()) } catch { stream.cancel(); throw error }
        return stream
    }
    func close() { drop() }

    // MARK: Connection

    func connect() async throws {
        if joined { return }
        if let joining { return try await joining.value }
        let work = Task { try await join() }
        joining = work
        defer { joining = nil }
        try await work.value
    }

    private func join() async throws {
        drop()
        let token = generation
        let socket = network.webSocketTask(with: relay.socket)
        socket.maximumMessageSize = 1_000_000
        self.socket = socket
        socket.resume()
        let limit = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            socket.cancel()
        }
        defer { limit.cancel() }
        do {
            try await write(Outgoing(topic: topic, event: "phx_join", payload: Join(), ref: "1", join_ref: "1"), to: socket)
            while true {
                guard let message = Self.decode(try await socket.receive()), message.event == "phx_reply", message.ref == "1" else { continue }
                guard message.payload?.status == "ok", token == generation else { throw LinkError.unavailable }
                break
            }
        } catch {
            if token == generation { drop() }
            throw LinkError.unavailable
        }
        joined = true
        heartbeatAnswered = true
        tasks = [Task { [weak self] in await self?.listen(to: socket, token) },
                 Task { [weak self] in await self?.beat(socket, token) }]
    }

    private func drop() {
        generation = UUID()
        joined = false
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        tasks.forEach { $0.cancel() }
        tasks = []
        let open = streams.values
        streams = [:]
        open.forEach { $0.cancel() }
        lost?.resume()
        lost = nil
    }

    private func listen(to socket: URLSessionWebSocketTask, _ token: UUID) async {
        while token == generation {
            guard let raw = try? await socket.receive() else { break }
            guard token == generation else { return }
            guard let message = Self.decode(raw) else { continue }
            if message.topic == "phoenix" { heartbeatAnswered = true }
            guard message.topic == topic else { continue }
            if ["phx_close", "phx_error"].contains(message.event) { break }
            if message.event == "broadcast", let part = message.payload?.payload { deliver(part) }
        }
        if token == generation { drop() }
    }
    private func beat(_ socket: URLSessionWebSocketTask, _ token: UUID) async {
        while token == generation {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard token == generation else { return }
            guard heartbeatAnswered else { return drop() }
            heartbeatAnswered = false
            sends += 1
            try? await write(Outgoing(topic: "phoenix", event: "heartbeat", payload: [String: String](), ref: "\(sends)", join_ref: nil), to: socket)
        }
    }

    private func deliver(_ part: Part) {
        guard part.f != side.rawValue, part.n >= 0, let data = Data(base64Encoded: part.b) else { return }
        if let stream = streams[part.s] { return stream.receive(part.n, data, last: part.e == true) }
        guard side == .mac, part.n == 0, data.isEmpty, UUID(uuidString: part.s) != nil, streams.count < 6, let accept else { return }
        accept(stream(part.s, expecting: 1, sending: 0))
    }
    private func stream(_ id: String, expecting next: Int, sending first: Int) -> RelayStream {
        let stream = RelayStream(expecting: next, sending: first, push: { [weak self] number, data in
            guard let self else { throw LinkError.unavailable }
            try await self.push(id, number, data)
        }, finish: { [weak self] number in Task { await self?.finish(id, number) } })
        streams[id] = stream
        return stream
    }
    private func finish(_ id: String, _ number: Int) async {
        guard streams.removeValue(forKey: id) != nil, side == .mac else { return }
        // Without this, a phone whose request was refused would wait for its deadline.
        try? await push(id, number, Data(), last: true)
    }

    private func push(_ id: String, _ number: Int, _ data: Data, last: Bool = false) async throws {
        guard joined, let socket else { throw LinkError.unavailable }
        sends += 1
        let part = Part(s: id, f: side.rawValue, n: number, b: data.base64EncodedString(), e: last ? true : nil)
        try await write(Outgoing(topic: topic, event: "broadcast", payload: Broadcast(payload: part), ref: "\(sends)", join_ref: "1"), to: socket)
    }
    private func write(_ message: some Encodable, to socket: URLSessionWebSocketTask) async throws {
        try await socket.send(.string(String(decoding: try JSONEncoder().encode(message), as: UTF8.self)))
    }
    private static func decode(_ message: URLSessionWebSocketTask.Message) -> Incoming? {
        guard case let .string(text) = message else { return nil }
        return try? JSONDecoder().decode(Incoming.self, from: Data(text.utf8))
    }
}
