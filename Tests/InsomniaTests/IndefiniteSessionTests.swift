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

}
