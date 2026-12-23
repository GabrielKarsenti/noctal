import XCTest
@preconcurrency import Network
@testable import Insomnia

@MainActor
final class PhoneControlsTests: XCTestCase {
    func testNewerAnalyticsCacheWinsAndExpires() throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root.appending(path:"AI Usage"),withIntermediateDirectories:true)
        let status = root.appending(path:"Insomnia/ClaudeUsage.json")
        let history = root.appending(path:"history.json")
        let cache = root.appending(path:"AI Usage/claude-limits.json")
        let sample = #"{"updatedAt":1797925470000,"usage":{"seven_day":{"utilization":15,"resets_at":"2026-12-26T05:00:00Z"}}}"#
        try Data(sample.utf8).write(to:cache)
        let now = Date(timeIntervalSince1970:1797925480)
        let reading = LocalMetrics.claudePlan(history:history,status:status,now:now)
        XCTAssertEqual(reading.first?.remaining,85)
        XCTAssertEqual(reading.first?.source,.account)
        XCTAssertFalse(try XCTUnwrap(reading.first).isActionable(at: now))
        XCTAssertTrue(LocalMetrics.claudePlan(history:history,status:status,now:now.addingTimeInterval(604800)).isEmpty)
    }

    func testLiveCommands() async throws {
        let h = Harness()
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { prefs.removePersistentDomain(forName:name); h.home.destroy() }
        let m = h.makeManager()
        let controls = PhoneControls(manager:m,defaults:prefs)
        await m.sleepAtCodexRemaining(25,orAgentsIdle:true)
        let pair = PhonePair.random()
        let server = FeedListener()
        let monitor = MacMonitor(home:FileManager.default.temporaryDirectory.appending(path:name))
        var handled = 0
        server.handle = { request in
            try await controls.apply(request)
            handled += 1
            return await monitor.read(rule:controls.rule,includeTitles:false,logs:[],now:Date()) { _ in false }
        }
        try server.start(pair:pair,advertise:false)
        defer { server.stop() }
        for _ in 1...100 where server.port == nil { try await Task.sleep(for:.milliseconds(20)) }
        let endpoint = NWEndpoint.hostPort(host:"127.0.0.1",port:try XCTUnwrap(server.port))
        let initial = controls.rule
        let stale = PhoneRequest(.turnOff,rule:initial)
        do {
            _ = try await LiveLink.receive(pair:.random(),from:endpoint,request:stale)
            XCTFail("Unpaired control accepted")
        } catch {}
        XCTAssertEqual(handled,0)
        for (action,target,active,left) in [(PhoneRequest.Action.refresh,nil,true,25),(.threshold,24,true,24),(.turnOff,nil,false,24),(.threshold,25,false,25),(.turnOn,nil,true,25)] {
            let result = try await LiveLink.receive(pair:pair,from:endpoint,request:.init(action,rule:controls.rule,target:target))
            XCTAssertEqual(result.rule.enabled,active)
            XCTAssertEqual(result.rule.remaining,left)
            XCTAssertTrue(result.rule.requiresIdle)
            XCTAssertEqual(h.guardFake.sleepDisabled,active)
            if left == 24 && active {
                do { try await controls.apply(stale); XCTFail("stale control accepted") } catch {}
            }
        }
        XCTAssertEqual(handled,5)
        XCTAssertEqual(try h.store.loadSession()?.codexLimit,75)
        XCTAssertTrue(m.session?.waitsForAgents == true)
        await m.end(reason:.user)
    }

    func testRefreshRereadsWindowsAndRetainsSourceTime() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let status = home.appending(path:"ClaudeUsage.json")
        let panel = home.appending(path:"ClaudeDesktopReading.json")
        let now = Date(timeIntervalSince1970: 1797925470)
        func readings(_ offset: Double) -> [PlanWindow] {
            LocalMetrics.claudePlan(history:home.appending(path:"empty"),status:status,now:now.addingTimeInterval(offset))
        }
        let sample = #"{"measured":1797925470,"rate_limits":{"five_hour":{"used_percentage":68,"resets_at":1797937200},"seven_day":{"used_percentage":15,"resets_at":1798261200}}}"#
        try Data(sample.utf8).write(to:panel)
        XCTAssertEqual(readings(0).map { $0.remaining },[85,32])
        XCTAssertEqual(readings(120).first?.measured,now)
        try Data(sample.replacingOccurrences(of:"1797925470",with:"1797925570").replacingOccurrences(of:":68",with:":74").utf8).write(to:status)
        XCTAssertEqual(readings(120).last?.remaining,26)
        XCTAssertEqual(readings(120).last?.source,.statusLine)
        XCTAssertEqual(readings(12000).map { $0.minutes },[10080])
    }

    func testRequestValidation() throws {
        let key = PhonePair.random()
        let challenge = Data(repeating:1,count:32)
        let rule = MacRule(enabled:true,remaining:25,requiresIdle:true,leaseEnd:nil)
        let request = PhoneRequest(.threshold,rule:rule,target:30)
        var packet = try key.request(request,challenge:challenge)
        XCTAssertEqual(try key.decodeRequest(packet,challenge:challenge),request)
        XCTAssertThrowsError(try key.decodeRequest(packet,challenge:Data(repeating:2,count:32)))
        XCTAssertThrowsError(try key.decodeRequest(key.proof(challenge),challenge:challenge))
        packet[0] ^= 1
        XCTAssertThrowsError(try key.decodeRequest(packet,challenge:challenge))
        for value in [-1,100,255] {
            XCTAssertThrowsError(try key.request(.init(.threshold,rule:rule,target:value),challenge:challenge))
        }
    }
}

extension PhoneControlsTests {
    func testSavedPolicySurvivesRestartAndKeepsOriginalDeadline() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let first = h.makeManager()
        var policy = StopPolicy(timing: .duration(minutes: 12), codex: .init(remaining: 20, window: 300))
        let saved = await first.savePhonePolicy(policy)
        XCTAssertNil(saved)
        let started = await first.startsWithSavedPhonePolicy()
        XCTAssertTrue(started)
        let deadline = try XCTUnwrap(first.session?.stopAt)
        XCTAssertEqual(deadline.timeIntervalSince(h.clock.now), 720, accuracy: 1)

        h.clock.now = h.clock.now.addingTimeInterval(64)
        await first.setDuration(nil, renewing: true)
        XCTAssertEqual(first.session?.stopAt, deadline)
        XCTAssertGreaterThan(first.session?.endsAt ?? .distantPast, h.clock.now)

        policy.claude = .init(remaining: 25, window: 10_080)
        policy.idleSeconds = 45
        let edited = await first.savePhonePolicy(policy)
        XCTAssertNil(edited)
        XCTAssertEqual(first.session?.stopAt, deadline)
        let restarted = h.makeManager()
        await restarted.reconcile()
        XCTAssertEqual(restarted.session?.stopPolicy, policy)
        XCTAssertEqual(try XCTUnwrap(restarted.session?.stopAt).timeIntervalSince(deadline), 0, accuracy: 1)
        await restarted.end(reason: .user)
        let newLaunch = h.makeManager()
        XCTAssertEqual(newLaunch.savedPhonePolicy, policy)
        XCTAssertFalse(newLaunch.isActive)
    }

    func testIndefiniteAndAbsoluteEndTimeValidation() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        let indefinite = await m.savePhonePolicy(.init())
        XCTAssertNil(indefinite)
        let started = await m.startsWithSavedPhonePolicy()
        XCTAssertTrue(started)
        XCTAssertTrue(m.session?.isIndefinite == true)
        let invalid = await m.savePhonePolicy(.init(timing: .endTime(h.clock.now.addingTimeInterval(-1))))
        XCTAssertEqual(invalid, .invalid)
        XCTAssertTrue(m.session?.isIndefinite == true)
        let deadline = h.clock.now.addingTimeInterval(3600)
        let absolute = await m.savePhonePolicy(.init(timing: .endTime(deadline)))
        XCTAssertNil(absolute)
        XCTAssertEqual(m.scheduledDeadline, deadline)
        XCTAssertFalse(m.session?.renewsLease == true)
        await m.end(reason: .user)
        h.clock.now = deadline.addingTimeInterval(1)
        let restarted = await m.startsWithSavedPhonePolicy()
        XCTAssertFalse(restarted)
    }

    func testAnyConditionWinsOnlyWithFreshMatchingWindow() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        let policy = StopPolicy(codex: .init(remaining: 20, window: 300),
                                claude: .init(remaining: 25, window: 10_080), idleSeconds: 30)
        let saved = await m.savePhonePolicy(policy)
        XCTAssertNil(saved)
        let started = await m.startsWithSavedPhonePolicy()
        XCTAssertTrue(started)

        func snapshot(codex: [PlanWindow], claude: [PlanWindow], idle: MonitorSnapshot.IdleObservation) -> MonitorSnapshot {
            .init(version: 1, captured: h.clock.now,
                  codex: .init(provider: .codex, windows: codex, jobs: [], observed: false),
                  claude: .init(provider: .claude, windows: claude, jobs: [], observed: false),
                  rule: .init(enabled: true, remaining: nil, requiresIdle: false, leaseEnd: nil),
                  includesTitles: false, activityMeasured: h.clock.now, idle: idle)
        }
        let now = h.clock.now
        let wrongWindow = PlanWindow(minutes: 10_080, used: 99, measured: now, resets: now.addingTimeInterval(300), source: .rollout)
        let stale = PlanWindow(minutes: 300, used: 99, measured: now.addingTimeInterval(-901), resets: now.addingTimeInterval(300), source: .rollout)
        let manual = PlanWindow(minutes: 10_080, used: 95, measured: now, resets: now.addingTimeInterval(300), source: .desktop)
        for observed in [MonitorSnapshot.IdleObservation.idle, .idle, .idle, .unavailable, .idle, .idle, .idle] {
            h.clock.now = h.clock.now.addingTimeInterval(10)
            await m.pollPhoneRule { _ in snapshot(codex: [wrongWindow, stale], claude: [manual], idle: observed) }
            XCTAssertTrue(m.isActive)
        }
        let trusted = PlanWindow(minutes: 10_080, used: 75, measured: h.clock.now,
                                 resets: now.addingTimeInterval(300), source: .statusLine)
        await m.pollPhoneRule { _ in snapshot(codex: [wrongWindow], claude: [trusted], idle: .busy) }
        XCTAssertFalse(m.isActive)
        XCTAssertEqual(h.guardFake.calls, ["disablesleep 1", "disablesleep 0"])

        let restarted = await m.startsWithSavedPhonePolicy()
        XCTAssertTrue(restarted)
        for _ in 0..<4 {
            h.clock.now = h.clock.now.addingTimeInterval(10)
            await m.pollPhoneRule { _ in snapshot(codex: [], claude: [], idle: .idle) }
        }
        XCTAssertFalse(m.isActive)
    }

    func testExtendedCommandsRejectOutdatedStateAndInvalidRules() async throws {
        let h = Harness()
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name); h.home.destroy() }
        let m = h.makeManager()
        let controls = PhoneControls(manager: m, defaults: prefs)
        let pair = PhonePair.random()
        let listener = FeedListener()
        listener.handle = { request in
            var rejection: MonitorSnapshot.ControlRejection?
            do { try await controls.apply(request) }
            catch { rejection = error as? MonitorSnapshot.ControlRejection ?? .failed }
            return MonitorSnapshot(version: 1, captured: Date(),
                codex: .init(provider: .codex, windows: [], jobs: [], observed: false),
                claude: .init(provider: .claude, windows: [], jobs: [], observed: false),
                rule: controls.rule, includesTitles: false, rejection: rejection)
        }
        try listener.start(pair: pair, advertise: false)
        defer { listener.stop() }
        for _ in 1...100 where listener.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let initial = controls.rule
        let invalid = PhoneRequest(control: .saveRule, rule: initial, policy: .init(idleSeconds: 1))
        let rejected = try await LiveLink.receive(pair: pair, from: endpoint, request: invalid)
        XCTAssertEqual(rejected.rejection, .invalid)
        XCTAssertEqual(rejected.rule, initial)

        let policy = StopPolicy(timing: .duration(minutes: 90), claude: .init(remaining: 30, window: 300))
        let save = PhoneRequest(control: .saveRule, rule: initial, policy: policy)
        let confirmed = try await LiveLink.receive(pair: pair, from: endpoint, request: save)
        XCTAssertEqual(confirmed.rule.policy, policy)
        XCTAssertEqual(confirmed.rule.power, .off)

        let stale = PhoneRequest(control: .turnOn, rule: initial)
        let conflict = try await LiveLink.receive(pair: pair, from: endpoint, request: stale)
        XCTAssertEqual(conflict.rejection, .changed)
        XCTAssertFalse(m.isActive)

        let on = PhoneRequest(control: .turnOn, rule: confirmed.rule)
        do {
            _ = try await LiveLink.receive(pair: .random(), from: endpoint, request: on)
            XCTFail("Unpaired extended control accepted")
        } catch {}
        XCTAssertFalse(m.isActive)
        let active = try await LiveLink.receive(pair: pair, from: endpoint, request: on)
        XCTAssertEqual(active.rule.power, .on)
        XCTAssertTrue(h.guardFake.sleepDisabled)
        let off = try await LiveLink.receive(pair: pair, from: endpoint, request: .init(control: .turnOff, rule: active.rule))
        XCTAssertEqual(off.rule.power, .off)
        XCTAssertFalse(h.guardFake.sleepDisabled)
    }
}
