import XCTest
@testable import Insomnia

@MainActor
final class CombinedSleepTests: XCTestCase {
    func testEarlyIdleSleepAndLeaseRenewal() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.sleepAtCodexRemaining(60)
        let start = m.session?.startedAt
        await m.sleepAtCodexRemaining(65, orAgentsIdle: true)
        XCTAssertEqual(m.session?.startedAt, start)
        XCTAssertTrue(m.remainingText.contains("65%"))
        XCTAssertTrue(m.remainingText.contains("Claude"))
        for used: Double? in [nil, 0, 34.999, 25, nil, 32, 15, 34] {
            h.clock.now.addTimeInterval(10)
            await m.pollAgentActivity { false }
            await m.pollCodexUsage(read: { used }, checking: { true }, sleep: { XCTFail() })
            XCTAssertTrue(m.isActive)
            XCTAssertTrue(h.guardFake.sleepDisabled)
        }
        let saved = try XCTUnwrap(h.store.loadSession())
        XCTAssertEqual(saved.codexLimit, 35)
        XCTAssertTrue(saved.waitsForAgents)
        XCTAssertGreaterThan(saved.remaining(at: h.clock.now), 240)
        for busy in [true, true, false, false, false, true, false, false, false] {
            h.clock.now.addTimeInterval(10)
            await m.pollCodexUsage(read: { 28 }, checking: { busy }, sleep: { XCTFail() })
            XCTAssertTrue(m.isActive)
        }
        h.clock.now.addTimeInterval(10)
        var requests = 0
        for _ in 0..<2 {
            await m.pollCodexUsage(read: { 28 }, checking: { false }, sleep: {
                XCTAssertFalse(h.guardFake.sleepDisabled)
                XCTAssertNil(try h.store.loadSession())
                requests += 1
            })
        }
        XCTAssertEqual(requests, 1)
        XCTAssertNil(m.session)
    }

    func testLimitEvenWhileBusy() async {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.sleepAtCodexRemaining(65, orAgentsIdle: true)
        var requests = 0
        await m.pollCodexUsage(read: { 35 }, checking: { true }, sleep: { requests += 1 })
        XCTAssertEqual(requests, 1)
        XCTAssertNil(m.session)
    }

    func testLongGapRestartsIdleEvenWithoutUsage() async {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.sleepAtCodexRemaining(65, orAgentsIdle: true)
        for delay in [0.0,10,10,50,10,10] {
            h.clock.now.addTimeInterval(delay)
            await m.pollCodexUsage(read: { nil }, checking: { false }, sleep: { XCTFail() })
        }
        h.clock.now.addTimeInterval(10)
        var requests = 0
        await m.pollCodexUsage(read: { nil }, checking: { false }, sleep: { requests += 1 })
        XCTAssertEqual(requests, 1)
    }

    func testRearmIfNewWorkOrNewWeekArrivesDuringCleanup() async throws {
        for busyAgain in [true, false] {
            let h = Harness()
            defer { h.home.destroy() }
            let m = h.makeManager()
            await m.sleepAtCodexRemaining(65, orAgentsIdle: true)
            for _ in 0..<4 {
                h.clock.now.addTimeInterval(10)
                await m.pollCodexUsage(read: {
                    busyAgain ? 28 : (m.isActive ? 38 : 1)
                }, checking: {
                    !m.isActive && busyAgain
                }, sleep: { XCTFail() })
            }
            XCTAssertEqual(try h.store.loadSession()?.codexLimit, 35)
            XCTAssertEqual(m.session?.waitsForAgents, true)
            XCTAssertTrue(h.guardFake.sleepDisabled)
            await m.end(reason: .user)
        }
    }

    func testModeChangeDuringReadCannotSleep() async {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.sleepAtCodexRemaining(65, orAgentsIdle: true)
        await m.pollCodexUsage(read: { 28 }, checking: {
            await m.setDuration(nil)
            return false
        }, sleep: { XCTFail() })
        XCTAssertEqual(m.session?.isIndefinite, true)
        XCTAssertNil(m.session?.codexLimit)
        XCTAssertEqual(m.session?.waitsForAgents, false)
        await m.end(reason: .user)
    }
}
