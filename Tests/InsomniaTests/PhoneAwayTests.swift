import Foundation
import Synchronization
import XCTest
@testable import Insomnia

extension ChatDetail {
    static func example(_ id: String, messages: Int = 4) -> ChatDetail {
        ChatDetail(chat: ChatItem(id: id, agent: .claude, title: "Test", cwd: "/tmp", project: "tmp", updated: 0, archived: false,
                                  indexed: true, messages: messages, turn: "finished", oneOff: false),
                   first: "Hello", messages: [], actions: [], files: [])
    }
}

/// The phone's link away from Wi-Fi, and what it can ask about a chat.
@MainActor
final class PhoneAwayTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func snapshot(jobs: [WorkItem] = [], codex: [PlanWindow] = [], claude: [PlanWindow] = [], now: Date = Date()) -> MonitorSnapshot {
        MonitorSnapshot(version: 1, captured: now, codex: .init(provider: .codex, windows: codex, jobs: jobs, observed: true),
                        claude: .init(provider: .claude, windows: claude, jobs: [], observed: true),
                        rule: MacRule(enabled: false, remaining: nil, requiresIdle: false, leaseEnd: nil), includesTitles: true)
    }

    /// Two streams joined in memory, standing in for the relay.
    private final class Joined: Sendable {
        let ends = Mutex<(phone: RelayStream?, mac: RelayStream?)>((nil, nil))
        let seen = Mutex<[Data]>([])
        func make() -> (phone: RelayStream, mac: RelayStream) {
            let phone = RelayStream(expecting: 0, sending: 1, push: { number, data in
                self.seen.withLock { $0.append(data) }
                self.ends.withLock { $0.mac }?.receive(number, data)
            }, finish: { _ in })
            let mac = RelayStream(expecting: 1, sending: 0, push: { number, data in
                self.seen.withLock { $0.append(data) }
                self.ends.withLock { $0.phone }?.receive(number, data)
            }, finish: { number in self.ends.withLock { $0.phone }?.receive(number, Data(), last: true) })
            ends.withLock { $0 = (phone, mac) }
            return (phone, mac)
        }
    }

    func testRelayCarriesTheSameSealedProtocol() async throws {
        let pair = PhonePair.random(), listener = FeedListener()
        let long = (0..<128).map { WorkItem(id: "\($0)", provider: .codex, title: "Secret launch " + String(repeating: "x", count: 900), state: .finished,
                                            updated: Date(), started: nil, model: nil, tokens: nil, partial: false) }
        let reading = snapshot(jobs: long)
        try listener.start(pair: pair, advertise: false)
        defer { listener.stop() }
        listener.snapshot = reading
        listener.handleChat = { request in ChatReply(problem: "asked \(request.chat)") }

        let joined = Joined()
        var ends = joined.make()
        listener.accept(ends.mac)
        let received = try await LiveLink.receive(pair: pair, over: ends.phone, seconds: 5)
        XCTAssertEqual(received, reading)
        let parts = joined.seen.withLock { $0 }
        XCTAssertGreaterThan(parts.count, 3, "a long report travels in parts the relay accepts")
        XCTAssertTrue(parts.allSatisfy { $0.count <= RelayStream.partSize && $0.range(of: Data("Secret".utf8)) == nil })

        ends = joined.make()
        listener.accept(ends.mac)
        let reply = try await LiveLink.ask(ChatRequest(ask: .summary, chat: "tag", job: UUID()), pair: pair, over: ends.phone, seconds: 5)
        XCTAssertEqual(reply.problem, "asked tag")

        // A stranger who somehow found the channel learns nothing, and finds out at once.
        ends = joined.make()
        listener.accept(ends.mac)
        let began = Date()
        do {
            _ = try await LiveLink.receive(pair: .random(), over: ends.phone, seconds: 5)
            XCTFail("Unpaired clients must not receive a snapshot")
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }

    func testRelayStreamPutsPartsInOrderAndEnds() async throws {
        let stream = RelayStream(expecting: 0, sending: 0, push: { _, _ in }, finish: { _ in })
        stream.receive(2, Data("c".utf8), last: true)
        stream.receive(1, Data("b".utf8))
        async let text = stream.read(3)
        try await Task.sleep(for: .milliseconds(30))
        stream.receive(0, Data("a".utf8))
        stream.receive(0, Data("z".utf8))
        let value = try await text
        XCTAssertEqual(String(decoding: value, as: UTF8.self), "abc")
        do { _ = try await stream.read(1); XCTFail("nothing can follow the last part") } catch {}
        let waiting = RelayStream(expecting: 0, sending: 0, push: { _, _ in }, finish: { _ in })
        Task { try? await Task.sleep(for: .milliseconds(30)); waiting.cancel() }
        do { _ = try await waiting.read(1); XCTFail("cancelling must end a waiting read") } catch {}
    }

    func testChannelNameComesFromTheKeyAlone() throws {
        let a = PhonePair.random(), same = try PhonePair(code: a.code), b = PhonePair.random()
        XCTAssertEqual(a.relayTopic, same.relayTopic)
        XCTAssertNotEqual(a.relayTopic, b.relayTopic)
        XCTAssertFalse(a.relayTopic.contains(a.serviceName))
        XCTAssertEqual(RelayHost.noctal.socket.scheme, "wss")
    }

    func testChatRequestsAreSealedToOneChallenge() throws {
        let pair = PhonePair.random(), challenge = Data(repeating: 1, count: 32), other = Data(repeating: 2, count: 32)
        let request = ChatRequest(ask: .summary, chat: "secret-tag", job: UUID())
        let packet = try pair.sealChat(request, challenge: challenge)
        XCTAssertNil(packet.range(of: Data("secret-tag".utf8)))
        XCTAssertEqual(try pair.openChat(packet, challenge: challenge), request)
        XCTAssertThrowsError(try pair.openChat(packet, challenge: other))
        XCTAssertThrowsError(try PhonePair.random().openChat(packet, challenge: challenge))
        XCTAssertFalse(pair.acceptsControlMarker(pair.chatMarker(for: challenge), for: challenge))
        XCTAssertFalse(pair.acceptsSettingsMarker(pair.chatMarker(for: challenge), for: challenge))
        XCTAssertFalse(pair.accepts(pair.chatMarker(for: challenge), for: challenge))
        XCTAssertThrowsError(try pair.sealChat(ChatRequest(ask: .summary, chat: "", job: UUID()), challenge: challenge))
        XCTAssertThrowsError(try pair.sealChat(ChatRequest(ask: .summary, chat: String(repeating: "x", count: 81), job: UUID()), challenge: challenge))
    }

    /// Phones from before could send prompts. The Mac no longer understands those requests.
    func testPromptsFromOlderPhonesAreRefused() throws {
        struct OldRequest: Codable { let ask, chat: String; let job: UUID; let text: String }
        struct OldOffers: Codable { let summaries, prompts: Bool }
        let pair = PhonePair.random(), challenge = Data(repeating: 1, count: 32)
        let packet = try pair.seal(OldRequest(ask: "prompt", chat: "tag", job: UUID(), text: "Ship it"), as: "chat-request-v1", challenge: challenge, limit: 4096)
        XCTAssertThrowsError(try pair.openChat(packet, challenge: challenge))
        let offers = try JSONDecoder().decode(OldOffers.self, from: JSONEncoder().encode(MonitorSnapshot.Offers(summaries: true, settings: true)))
        XCTAssertTrue(offers.summaries)
        XCTAssertFalse(offers.prompts)
        XCTAssertNil(try JSONDecoder().decode(MonitorSnapshot.Offers.self, from: JSONEncoder().encode(offers)).settings)
    }

    /// A phone or Mac that hasn't been updated yet ignores the new fields.
    func testReportsStayReadableAcrossVersions() throws {
        struct OldWindow: Codable { let minutes: Int; let used: Double; let measured, resets: Date; let source: String }
        let now = Date()
        var report = snapshot(claude: [.init(minutes: 300, used: 5, measured: now, resets: now.addingTimeInterval(60), source: .account)], now: now)
        let old = try JSONDecoder().decode(MonitorSnapshot.self, from: JSONEncoder().encode(report))
        XCTAssertNil(old.offers)
        XCTAssertNil(old.usageCheck)
        report.claude.windows[0].backsRule = true
        let window = try JSONDecoder().decode(OldWindow.self, from: JSONEncoder().encode(report.claude.windows[0]))
        XCTAssertEqual(window.source, "account")
    }

    // MARK: Live usage

    func testLiveUsageShowsTheNewestReadingWithoutTouchingTheRule() async throws {
        let now = Date(), week = now.addingTimeInterval(5 * 86_400), stale = now.addingTimeInterval(-7200)
        let account: [String: Any] = ["updatedAt": now.addingTimeInterval(-1).timeIntervalSince1970 * 1000, "limits": ["rateLimits": [
            "limitId": "codex", "primary": ["usedPercent": 40, "windowDurationMins": 10_080, "resetsAt": Int(week.timeIntervalSince1970)]]]]
        let limits: [String: Any] = ["updatedAt": now.addingTimeInterval(-1).timeIntervalSince1970 * 1000, "usage": [
            "five_hour": ["utilization": 12.5, "resets_at": ISO8601DateFormatter().string(from: now.addingTimeInterval(3600))],
            "seven_day": ["utilization": 300, "resets_at": ISO8601DateFormatter().string(from: week)]]]
        try JSONSerialization.data(withJSONObject: account).write(to: folder.appending(path: "account.json"))
        try JSONSerialization.data(withJSONObject: limits).write(to: folder.appending(path: "claude-limits.json"))

        let runs = Mutex(0)
        let usage = LiveUsage(folder: folder) {
            runs.withLock { $0 += 1 }
            return Data(#"{"codex":true,"claude":false}"#.utf8)
        }
        let finished = expectation(description: "asked")
        usage.refresh(now: now) { finished.fulfill() }
        usage.refresh(now: now)
        XCTAssertEqual(usage.check?.running, true)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(usage.check, .init(running: false, failed: [.claude]))
        usage.refresh(now: now.addingTimeInterval(5))
        XCTAssertEqual(runs.withLock { $0 }, 1, "opening the app twice asks once")

        let old = PlanWindow(minutes: 10_080, used: 30, measured: stale, resets: week, source: .rollout)
        let original = snapshot(codex: [old], now: now)
        var shown = original
        usage.apply(to: &shown)
        XCTAssertEqual(original.codex.windows, [old])
        XCTAssertEqual(shown.codex.windows.map(\.used), [40])
        XCTAssertEqual(shown.codex.windows.first?.backsRule, old.isActionable(at: now) ? true : nil)
        XCTAssertEqual(shown.claude.windows.map(\.minutes), [300], "an impossible percentage is dropped")

        // A chat log can be newer than the last answer from the account.
        let newer = PlanWindow(minutes: 10_080, used: 41, measured: now, resets: week, source: .rollout)
        shown = snapshot(codex: [newer], now: now)
        usage.apply(to: &shown)
        XCTAssertEqual(shown.codex.windows, [newer])
    }

    // MARK: Summaries

    private func finish(_ chats: PhoneChats, _ request: ChatRequest,
                        until done: (ChatReply) -> Bool) async throws -> ChatReply {
        for _ in 0..<200 {
            let reply = chats.answer(request, id: "real")
            if done(reply) { return reply }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("no final answer")
        return ChatReply()
    }

    func testSummaryIsWrittenOnceForAnUnchangedChat() async throws {
        let count = Mutex(4), runs = Mutex(0)
        var tools = PhoneChats.Tools()
        tools.unavailable = { nil }
        tools.live = { [:] }
        tools.chat = { .example($0, messages: count.withLock { $0 }) }
        tools.summarize = { detail, state in
            runs.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(50))
            return ChatSummary(happened: "Built it", now: state, next: "Nothing needed.", made: Date(), messages: detail.chat.messages)
        }
        let file = folder.appending(path: "summaries.json")
        let chats = PhoneChats(tools: tools, shelf: ChatSummaries(file: file))
        let first = ChatRequest(ask: .summary, chat: "tag", job: UUID()), second = ChatRequest(ask: .summary, chat: "tag", job: UUID())
        XCTAssertTrue(chats.answer(first, id: "real").working)
        XCTAssertTrue(chats.answer(second, id: "real").working)
        let done = try await finish(chats, first) { !$0.working }
        XCTAssertEqual(done.summary?.happened, "Built it")
        XCTAssertEqual(done.summary?.now, "Finished")
        XCTAssertEqual(done.summary?.next, "")
        _ = try await finish(chats, second) { !$0.working }
        XCTAssertEqual(runs.withLock { $0 }, 1)

        // After a restart the saved one is used until the chat grows.
        let later = PhoneChats(tools: tools, shelf: ChatSummaries(file: file))
        _ = try await finish(later, ChatRequest(ask: .summary, chat: "tag", job: UUID())) { !$0.working }
        XCTAssertEqual(runs.withLock { $0 }, 1)
        count.withLock { $0 = 6 }
        let update = ChatRequest(ask: .summary, chat: "tag", job: UUID())
        XCTAssertEqual(later.answer(update, id: "real").summary?.happened, "Built it", "the old one shows meanwhile")
        _ = try await finish(later, update) { !$0.working }
        XCTAssertEqual(runs.withLock { $0 }, 2)
        XCTAssertNotNil(later.answer(ChatRequest(ask: .summary, chat: "gone", job: UUID()), id: nil).problem)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    /// Every chat the phone lists must lead back to its real one. Prints counts only:
    /// NOCTAL_SUMMARY_CHECK=1 NOCTAL_ANALYTICS="$PWD/Analytics" AI_USAGE_DATA_DIR="$(mktemp -d)" swift test --filter testOptionalPhoneFindsRealChats
    func testOptionalPhoneFindsRealChats() async throws {
        guard ProcessInfo.processInfo.environment["NOCTAL_SUMMARY_CHECK"] == "1" else { throw XCTSkip("Set NOCTAL_SUMMARY_CHECK=1 to read real chats.") }
        let monitor = MacMonitor()
        let report = await monitor.read(rule: MacRule(enabled: false, remaining: nil, requiresIdle: false, leaseEnd: nil), includeTitles: false)
        let chats = PhoneChats(shelf: ChatSummaries(file: folder.appending(path: "summaries.json")))
        for source in [report.codex, report.claude] {
            var found: [String] = []
            for job in source.jobs {
                let known = await monitor.chatID(for: job.id)
                let id = try XCTUnwrap(known)
                if let detail = try? await ChatIndex().chat(id), detail.chat.id == id { found.append(id) }
            }
            print("CHATS \(source.provider.rawValue): found \(found.count) of \(source.jobs.count)")
            XCTAssertEqual(found.count, source.jobs.count)
            guard let id = found.first, ChatSummarizer.unavailable == nil else { continue }
            let request = ChatRequest(ask: .summary, chat: "tag", job: UUID()), began = Date()
            var reply = chats.answer(request, id: id)
            while reply.working, Date().timeIntervalSince(began) < 90 {
                try await Task.sleep(for: .milliseconds(200))
                reply = chats.answer(request, id: id)
            }
            print("SUMMARY \(source.provider.rawValue): \(String(format: "%.1f", Date().timeIntervalSince(began))) s, letters", reply.summary?.happened.count ?? 0, reply.summary?.now.count ?? 0, reply.summary?.next.count ?? 0, reply.problem ?? "")
            XCTAssertFalse(reply.summary?.happened.isEmpty ?? true)
        }
    }

    /// The Chats window from an empty index, closed and reopened on the way. Prints counts only.
    /// Runs like the test above.
    func testOptionalChatsWindowStartsFromNothing() async throws {
        guard ProcessInfo.processInfo.environment["NOCTAL_SUMMARY_CHECK"] == "1" else { throw XCTSkip("Set NOCTAL_SUMMARY_CHECK=1 to read real chats.") }
        if let reason = ChatSummarizer.unavailable { throw XCTSkip(reason) }
        let store = ChatStore(shelf: ChatSummaries(file: folder.appending(path: "summaries.json")))
        store.resume()
        try await Task.sleep(for: .seconds(3))
        store.stop()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(store.summaries.isEmpty, "a closed window writes nothing")
        store.resume()
        let began = Date()
        while store.summaries.count < 2, Date().timeIntervalSince(began) < 100 { try await Task.sleep(for: .milliseconds(500)) }
        print("STORE \(Int(Date().timeIntervalSince(began))) s, recent \(store.recent.count), summaries \(store.summaries.count), problem \(store.problem ?? "none")")
        XCTAssertGreaterThanOrEqual(store.summaries.count, 2)
        store.stop()
    }

    // MARK: Real relay

    /// Goes through the real relay with a throwaway pairing. Needs the internet.
    func testOptionalRealRelay() async throws {
        guard ProcessInfo.processInfo.environment["INSOMNIA_RELAY_TEST"] == "1" else {
            throw XCTSkip("Set INSOMNIA_RELAY_TEST=1 to go through the real relay.")
        }
        let pair = PhonePair.random(), listener = FeedListener()
        let jobs = (0..<128).map { WorkItem(id: "\($0)", provider: .codex, title: UUID().uuidString + String(repeating: "y", count: 900), state: .finished,
                                            updated: Date(), started: nil, model: nil, tokens: nil, partial: false) }
        let reading = snapshot(jobs: jobs)
        try listener.start(pair: pair, advertise: false)
        defer { listener.stop() }
        listener.snapshot = reading
        listener.handleChat = { _ in ChatReply(problem: "hello") }
        let mac = RelayClient(pair: pair, side: .mac), ups = Mutex(0)
        let hosting = Task {
            await mac.host(status: { if $0 { ups.withLock { $0 += 1 } } }, accept: { stream in Task { @MainActor in listener.accept(stream) } })
        }
        func wait(for count: Int) async throws {
            for _ in 0..<100 where ups.withLock({ $0 }) < count { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertGreaterThanOrEqual(ups.withLock { $0 }, count)
        }
        try await wait(for: 1)
        let phone = RelayClient(pair: pair, side: .phone)
        for round in 1...3 {
            let began = Date()
            let received = try await LiveLink.receive(pair: pair, over: phone.open(), seconds: 10)
            XCTAssertEqual(received, reading)
            print("Relay round \(round):", String(format: "%.0f ms", Date().timeIntervalSince(began) * 1000))
        }
        let reply = try await LiveLink.ask(ChatRequest(ask: .summary, chat: "tag", job: UUID()), pair: pair, over: phone.open(), seconds: 10)
        XCTAssertEqual(reply.problem, "hello")

        // The Mac wakes up or changes networks.
        await mac.reconnect()
        try await wait(for: 2)
        _ = try await LiveLink.receive(pair: pair, over: phone.open(), seconds: 10)
        await phone.close()
        _ = try await LiveLink.receive(pair: pair, over: phone.open(), seconds: 10)

        // Another pairing is on another channel, so nobody answers.
        let stranger = RelayClient(pair: .random(), side: .phone)
        do { _ = try await LiveLink.receive(pair: pair, over: stranger.open(), seconds: 2); XCTFail("wrong channel") } catch {}
        await stranger.close()
        await phone.close()
        await mac.end()
        await hosting.value
    }
}
