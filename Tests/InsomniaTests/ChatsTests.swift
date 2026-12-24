import Foundation
import XCTest
@testable import Insomnia

final class ChatsTests: XCTestCase {
    private func item(_ agent: ChatAgent = .claude, cwd: String = "/x/proj", messages: Int = 5) -> ChatItem {
        ChatItem(id: "11111111-2222-4333-8444-555555555555", agent: agent, title: "Road work", cwd: cwd, project: "proj",
                 updated: 1_798_000_000_000, archived: false, indexed: true, messages: messages, turn: "", oneOff: false)
    }
    private func message(_ seq: Int, _ role: String, _ text: String) -> ChatMessage { ChatMessage(seq: seq, role: role, at: nil, text: text) }

    func testDigestKeepsTheEndOfALongChatInsideItsBudget() {
        let long = String(repeating: "word ", count: 6_000)
        var messages = (1...50).map { message($0, $0 % 2 == 1 ? "user" : "assistant", "\($0) " + long) }
        messages.append(message(51, "user", "FINAL ASK"))
        messages.append(message(52, "assistant", long + "THE ENDING"))
        let detail = ChatDetail(chat: item(), first: "FIRST ASK", messages: messages, actions: ["Edited Road.swift"], files: [])
        for budget in [7_500, 2_000] {
            let text = ChatSummarizer.digest(detail, state: "Working", budget: budget)
            XCTAssertLessThan(text.count, budget * 6 / 5 + 400)
            for part in ["FIRST ASK", "FINAL ASK", "THE ENDING", "Edited Road.swift", "Status: Working"] { XCTAssertTrue(text.contains(part), part) }
        }
        let unanswered = ChatDetail(chat: item(), first: "", messages: [message(1, "user", "hello")], actions: [], files: [])
        XCTAssertTrue(ChatSummarizer.digest(unanswered, state: "Idle").contains("has not answered"))
        let linked = ChatDetail(chat: item(), first: "", messages: [message(1, "user", "x"), message(2, "assistant", "See [Road.swift](Sources/Road.swift:4) and **`run`**")], actions: [], files: [])
        XCTAssertTrue(ChatSummarizer.digest(linked, state: "Idle").hasSuffix("See Road.swift and run"))
    }

    func testPlainTextAnswerIsSplitIntoItsParts() {
        let (happened, now, next) = ChatSummarizer.split("**HAPPENED:** Fixed it.\nMore.\nNOW: Tests pass.\n- NEXT: Ship.")
        XCTAssertEqual([happened, now, next], ["Fixed it. More.", "Tests pass.", "Ship."])
        XCTAssertEqual(ChatSummarizer.split("Just a line").0, "Just a line")
        XCTAssertFalse(ChatSummaryText.asks("Nothing needed."))
        XCTAssertTrue(ChatSummaryText.asks("Run the tests."))
    }

    func testLiveClaudeChatsComeFromRunningProcessesOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "chats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (pid, id, status, kind, updated) in [(1, "AAA", "idle", "bg", 5), (2, "bbb", "busy", "interactive", 5), (3, "ccc", "busy", "interactive", 5), (4, "bbb", "idle", "interactive", 9)] {
            try Data(#"{"pid":\#(pid),"sessionId":"\#(id)","status":"\#(status)","kind":"\#(kind)","updatedAt":\#(updated)}"#.utf8).write(to: folder.appending(path: "\(pid).json"))
        }
        let live = LiveChats.claude(in: folder) { $0 != 3 }
        XCTAssertEqual(live, ["aaa": LiveChat(state: .finished, background: true), "bbb": LiveChat(state: .finished, background: false)])
    }

    /// Prints real summaries for reading, so it only runs when asked:
    /// NOCTAL_SUMMARY_CHECK=1 NOCTAL_ANALYTICS="$PWD/Analytics" swift test --filter ChatsTests/testOptionalLiveSummaries
    func testOptionalLiveSummaries() async throws {
        guard ProcessInfo.processInfo.environment["NOCTAL_SUMMARY_CHECK"] == "1" else { throw XCTSkip("Set NOCTAL_SUMMARY_CHECK=1 to read real summaries.") }
        if let reason = ChatSummarizer.unavailable { throw XCTSkip(reason) }
        let index = ChatIndex()
        for chat in try await index.list().filter({ $0.agent.hasTranscript && $0.messages > 3 }).prefix(8) {
            let detail = try await index.chat(chat.id), start = Date()
            do {
                let summary = try await ChatSummarizer.summarize(detail, state: "Finished")
                print("SUMMARY \(chat.agent.name) “\(chat.title)” \(String(format: "%.1f", Date().timeIntervalSince(start)))s\n  H \(summary.happened)\n  N \(summary.now)\n  X \(summary.next)")
                XCTAssertFalse(summary.happened.isEmpty)
            } catch { print("SUMMARY FAILED “\(chat.title)” \(String(format: "%.1f", Date().timeIntervalSince(start)))s \(error)") }
        }
    }
}
