import XCTest
@testable import Insomnia

@MainActor
final class CodexUsageTests: XCTestCase {
    func testOneShot() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.sleepAtCodexRemaining(60)
        h.clock.now = h.clock.now.addingTimeInterval(70)
        await m.pollCodexUsage(read: { 39 }, sleep: { XCTFail() })
        XCTAssertEqual(try h.store.loadSession()?.codexLimit, 40)
        XCTAssertEqual(m.session?.remaining(at: h.clock.now), 300)
        var requests = 0
        for _ in 0..<2 {
            await m.pollCodexUsage(read: { 40 }, sleep: {
                XCTAssertFalse(h.guardFake.sleepDisabled)
                XCTAssertNil(try h.store.loadSession())
                requests += 1
            })
        }
        XCTAssertEqual(requests, 1)
    }

    func testChangeMode() async {
        let h = Harness()
        defer { h.home.destroy() }
        let m = h.makeManager()
        await m.start(duration: 300, indefinite: true)
        await m.sleepAtCodexUsage(80)
        await m.pollCodexUsage(read: { nil }, sleep: { XCTFail() })
        XCTAssertEqual(m.session?.codexLimit, 80)
        await m.setDuration(nil)
        await m.pollCodexUsage(read: { 95 }, sleep: { XCTFail() })
        XCTAssertEqual(m.session?.isIndefinite, true)
        await m.end(reason: .user)
    }
}
