import Foundation

/// Answers the paired phone about one chat with a summary from Apple's
/// on-device model. That can take longer than one connection, so the phone
/// asks again with the same job until it's done.
@MainActor
final class PhoneChats {
    /// The parts that reach outside this class, replaced in tests.
    struct Tools: Sendable {
        var chat: @Sendable (String) async throws -> ChatDetail = { try await ChatIndex().chat($0) }
        var live: @Sendable () async -> [String: LiveChat] = { await LiveChats.all() }
        var unavailable: @Sendable () -> String? = { ChatSummarizer.unavailable }
        var summarize: @Sendable (ChatDetail, String) async throws -> ChatSummary = { try await ChatSummarizer.summarize($0, state: $1) }
    }

    private let tools: Tools
    private let shelf: ChatSummaries
    private var summaries: [UUID: ChatReply] = [:]
    private var writing: [String: Task<ChatReply, Never>] = [:]

    init(tools: Tools = Tools(), shelf: ChatSummaries = .shared) {
        self.tools = tools
        self.shelf = shelf
    }

    /// `id` is the real chat behind the tag the phone sent, if this Mac still has it.
    func answer(_ request: ChatRequest, id: String?) -> ChatReply {
        let job = request.job
        if let known = summaries[job] { return known }
        guard let id else { return ChatReply(problem: "This chat is no longer on your Mac.") }
        if let reason = tools.unavailable() { return ChatReply(problem: reason) }
        if summaries.count > 40 { summaries = summaries.filter(\.value.working) }
        let waiting = ChatReply(summary: shelf.all[id].map(Self.update), working: true)
        summaries[job] = waiting
        let work = writing[id] ?? Task { await write(id) }
        writing[id] = work
        Task {
            summaries[job] = await work.value
            writing[id] = nil
        }
        return waiting
    }
    private func write(_ id: String) async -> ChatReply {
        // Without this, macOS slows a menu bar app's work to a crawl.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Summarizing a chat for iPhone")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            let detail = try await tools.chat(id)
            guard detail.chat.messages > 0 else { return ChatReply(problem: "This chat has no messages to summarize yet.") }
            if let saved = shelf.all[id], saved.messages == detail.chat.messages { return ChatReply(summary: Self.update(saved)) }
            let summary = try await tools.summarize(detail, Self.state(detail.chat, await tools.live()[id]).label)
            shelf.keep(summary, for: id)
            return ChatReply(summary: Self.update(summary))
        } catch let failure as ChatIndex.Failure {
            return ChatReply(problem: failure.localizedDescription)
        } catch {
            Log.info("iPhone summary failed: \(error)")
            return ChatReply(problem: "The on-device model couldn’t summarize this chat.")
        }
    }
    static func state(_ chat: ChatItem, _ live: LiveChat?) -> WorkItem.State {
        // A log that stops mid-turn with nothing running was cut off.
        live?.state ?? (["working", "interrupted"].contains(chat.turn) ? .interrupted : .finished)
    }
    private static func update(_ summary: ChatSummary) -> ChatUpdate {
        ChatUpdate(happened: summary.happened, now: summary.now, next: ChatSummaryText.asks(summary.next) ? summary.next : "", made: summary.made)
    }
}
