import XCTest
@testable import Insomnia

@MainActor
final class IndefiniteSessionTests: XCTestCase {
    func testIndefiniteRenewsFiniteRecoveryLeaseAndStops() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.start(duration: 300, indefinite: true)
        XCTAssertEqual(m.session?.isIndefinite, true)
        XCTAssertEqual(m.countdownText, "∞")
        XCTAssertEqual(m.session?.endsAt, h.clock.now.addingTimeInterval(300))
        h.clock.now = h.clock.now.addingTimeInterval(60)
        await m.setDuration(nil, renewing: true)
        XCTAssertEqual(m.session?.endsAt, h.clock.now.addingTimeInterval(300))
        XCTAssertEqual(try h.store.loadSession(), m.session)
        _ = await m.end(reason: .user)
        await m.setDuration(nil, renewing: true)
        XCTAssertNil(m.session)
        XCTAssertFalse(h.guardFake.sleepDisabled)
    }

    func testCustomReplacesIndefiniteAndOldRenewalDoesNotOverrideIt() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.start(duration: 300, indefinite: true)
        await m.setDuration(1800)
        XCTAssertEqual(m.session?.isIndefinite, false)
        XCTAssertEqual(m.session?.endsAt, h.clock.now.addingTimeInterval(1800))
        await m.setDuration(nil, renewing: true)
        XCTAssertEqual(m.session?.isIndefinite, false)
        XCTAssertEqual(m.session?.endsAt, h.clock.now.addingTimeInterval(1800))
        _ = await m.end(reason: .user)
    }

    func testExpiredLeaseCannotRenewAndReconcileCleansUp() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.start(duration: 300, indefinite: true)
        let deadline = try XCTUnwrap(m.session?.endsAt)
        h.clock.now = deadline.addingTimeInterval(1)
        await m.setDuration(nil, renewing: true)
        XCTAssertEqual(m.session?.endsAt, deadline)
        await m.reconcile()
        XCTAssertNil(m.session)
        XCTAssertFalse(h.guardFake.sleepDisabled)
    }
    func testAgentSessionRenewsAndEndsOnlyAfterBothAgentsStayIdle() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.keepAwakeUntilAgentsFinish()
        XCTAssertEqual(m.session?.waitsForAgents, true)

        await m.pollAgentActivity { false }
        h.clock.now = h.clock.now.addingTimeInterval(20)
        await m.pollAgentActivity { true }
        XCTAssertTrue(h.guardFake.sleepDisabled)

        h.clock.now = h.clock.now.addingTimeInterval(40)
        await m.pollAgentActivity { false }
        XCTAssertEqual(m.session?.endsAt, h.clock.now.addingTimeInterval(300))
        XCTAssertEqual(try h.store.loadSession()?.waitsForAgents, true)

        h.clock.now = h.clock.now.addingTimeInterval(30)
        await m.pollAgentActivity { false }
        XCTAssertNil(m.session)
        XCTAssertFalse(h.guardFake.sleepDisabled)
    }

    func testKeepAwakeIndefinitelyClearsEveryRuleNowAndForThePhone() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let m = h.makeManager()
        let controls = PhoneControls(manager: m, defaults: prefs)
        XCTAssertFalse(controls.rule.selectedPolicy.isIndefinite, "the original rule applies until it is cleared")
        await m.keepAwakeIndefinitely()
        XCTAssertTrue(h.guardFake.sleepDisabled)
        XCTAssertEqual(m.session?.stopPolicy, StopPolicy())
        XCTAssertNil(m.session?.stopAt)
        XCTAssertEqual(controls.rule.power, .on)
        XCTAssertTrue(controls.rule.selectedPolicy.isIndefinite)

        // Off and on again from the phone keeps it that way.
        try await controls.apply(PhoneRequest(control: .turnOff, rule: controls.rule))
        XCTAssertFalse(h.guardFake.sleepDisabled)
        try await controls.apply(PhoneRequest(control: .turnOn, rule: controls.rule))
        XCTAssertEqual(m.session?.stopPolicy, StopPolicy())
        _ = await m.end(reason: .user)

        // It also replaces the rule of a session that is already running.
        await m.sleepAtCodexRemaining(25, orAgentsIdle: true)
        await m.keepAwakeIndefinitely()
        XCTAssertNil(m.session?.codexLimit)
        XCTAssertFalse(m.session?.waitsForAgents == true)
        XCTAssertTrue(controls.rule.selectedPolicy.isIndefinite)
        _ = await m.end(reason: .user)
    }

}
