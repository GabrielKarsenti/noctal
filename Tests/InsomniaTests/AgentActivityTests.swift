import XCTest
@testable import Insomnia

final class AgentActivityTests: XCTestCase {
    func testCodexReadsTheLatestTurnAcrossLogChunks() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        let complete = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        let aborted = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#
        let largeLine = #"{"type":"ignored","payload":""# + String(repeating: "x", count: 130_000) + #""}"#
        for (lines, expected) in [
            ([started, largeLine], true),
            ([started, largeLine, complete], false),
            ([complete, started, largeLine], true),
            ([started, aborted], false),
        ] {
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            XCTAssertEqual(AgentActivity.codexIsBusy(in: file), expected)
        }
    }

    func testLargePayloadsCannotEraseStateOrQuota() throws {
        let file = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        let weekly = #"{"timestamp":1800000000,"type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"window_minutes":300,"used_percent":94},"secondary":{"window_minutes":10080,"used_percent":35,"resets_at":1800003000}}}}"#
        let image = #"{"type":"response_item","data":""# + String(repeating:"z",count:5_000_000) + #""}"#
        let during = [started,weekly,image].joined(separator:"\n")
        try during.write(to:file,atomically:true,encoding:.utf8)
        XCTAssertEqual(AgentActivity.codexActivity(in:file),true)
        XCTAssertEqual(CodexUsage.read(file)?.percent,35)
        let aborted = #"{"type":"event_msg","payload":{"type":"task_aborted"}}"#
        try [during,aborted].joined(separator:"\n").write(to:file,atomically:true,encoding:.utf8)
        XCTAssertEqual(AgentActivity.codexActivity(in:file),false)
        try [aborted,String(started.dropLast(2))].joined(separator:"\n").write(to:file,atomically:true,encoding:.utf8)
        XCTAssertNil(AgentActivity.codexActivity(in:file))
    }
}
