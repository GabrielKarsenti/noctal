import AppKit
import Foundation

struct ChatRow: Equatable, Identifiable, Sendable {
    let id: String
    let agent: ChatAgent
    let title: String
    let project: String
    let date: Date
    let state: WorkItem.State
    let archived: Bool
    /// The matching words while searching, else the last summary.
    let note: String
}

struct ChatSection: Equatable, Identifiable, Sendable {
    let id: String
    let rows: [ChatRow]
}

enum ChatFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All", claude = "Claude", codex = "Codex", chatgpt = "ChatGPT"
    var id: String { rawValue }
    func allows(_ agent: ChatAgent) -> Bool {
        switch self {
        case .all: true
        case .claude: agent == .claude || agent == .claudeWeb
        case .codex: agent == .codex
        case .chatgpt: agent == .chatgpt
        }
    }
}

enum ChatSelection: Hashable, Sendable {
    case catchUp
    case chat(String)
}

@MainActor @Observable
final class ChatStore {
    private(set) var sections: [ChatSection] = []
    /// Recent chats for the catch-up page, busiest first.
    private(set) var recent: [ChatRow] = []
    private(set) var detail: ChatDetail?
    private(set) var detailState: WorkItem.State = .finished
    var summaries: [String: ChatSummary] { shelf.all }
    private(set) var summarizing: String?
    private(set) var summaryProblem: [String: String] = [:]
    private(set) var indexing: (done: Int, total: Int)?
    private(set) var problem: String?
    private(set) var loaded = false

    var selection: ChatSelection? = .catchUp { didSet { if selection != oldValue { selected() } } }
    var query = "" { didSet { if query != oldValue { queryChanged() } } }
    var filter = ChatFilter.all { didSet { arrange() } }
    var showArchived = false { didSet { arrange() } }

    private let index: ChatIndex
    private var chats: [String: ChatItem] = [:]
    private var order: [String] = []
    private var live: [String: LiveChat] = [:]
    private var hits: [ChatHit]?
    private var loop: Task<Void, Never>?
    private var searching: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private let shelf: ChatSummaries

    init(index: ChatIndex = ChatIndex(), shelf: ChatSummaries = .shared) {
        self.index = index
        self.shelf = shelf
    }

    // MARK: Refreshing

    /// Repeat checks wait while the window is covered. The first pass and any
    /// summary already being written still finish.
    var visible = true

    func resume() {
        visible = true
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await self?.refresh(updateIndex: false)
            await self?.refresh(updateIndex: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if self?.visible == true { await self?.refresh(updateIndex: true) }
            }
        }
    }
    func stop() {
        loop?.cancel(); loop = nil
        writer?.cancel(); writer = nil
        summarizing = nil
    }

    private func refresh(updateIndex: Bool) async {
        do {
            if updateIndex {
                try await index.update { [weak self] done, total in
                    // The first run is long enough to show. Later ones are not.
                    guard total > 20, done % 10 == 0 || done == total else { return }
                    Task { @MainActor in await self?.advance(done, of: total) }
                }
                indexing = nil
            }
            try await reload()
            await refreshDetail()
            writeSummaries()
        } catch {
            guard !Task.isCancelled else { return }
            indexing = nil
            problem = error.localizedDescription
            loaded = true
        }
    }
    private func advance(_ done: Int, of total: Int) async {
        guard loop != nil, done < total else { return }
        indexing = (done, total)
        // Newest chats are read first, so show them before the rest is done.
        if done % 50 == 0 { try? await reload() }
    }
    private func reload() async throws {
        let list = try await index.list(), running = await LiveChats.all()
        guard !Task.isCancelled else { return }
        chats = Dictionary(list.map { ($0.id, $0) }) { first, _ in first }
        order = list.map(\.id)
        live = running
        problem = nil
        loaded = true
        arrange()
        // A chat picked before the list arrived.
        if detail == nil, loading == nil { selected() }
    }

    private func state(_ chat: ChatItem) -> WorkItem.State {
        if let running = live[chat.id] { return running.state }
        // A log that stops mid-turn with nothing running was cut off.
        return ["working", "interrupted"].contains(chat.turn) ? .interrupted : .finished
    }
    private func row(_ chat: ChatItem, note: String? = nil) -> ChatRow {
        ChatRow(id: chat.id, agent: chat.agent, title: chat.title, project: chat.project, date: chat.date, state: state(chat),
                archived: chat.archived, note: note ?? summaries[chat.id]?.now ?? "")
    }

    private func arrange() {
        let now = Date(), calendar = Calendar.current
        let visible = order.compactMap { chats[$0] }.filter { filter.allows($0.agent) }
        let listed = visible.filter { !$0.oneOff || live[$0.id]?.state.active == true }
        recent = listed.filter { live[$0.id]?.state.active == true || ($0.agent.hasTranscript && !$0.archived && now.timeIntervalSince($0.date) < 86_400) }
            .map { row($0) }
            .sorted { ($0.state.active ? 1 : 0, $0.date) > ($1.state.active ? 1 : 0, $1.date) }
        if let hits {
            let found = hits.compactMap { hit in chats[hit.id].map { ($0, hit) } }.filter { filter.allows($0.0.agent) }
            let titles = found.filter(\.1.inTitle).sorted { $0.0.updated > $1.0.updated }
            let words = found.filter { !$0.1.inTitle }.sorted { $0.0.updated > $1.0.updated }
            sections = [("In the title", titles), ("In the chat", words)].filter { !$0.1.isEmpty }
                .map { name, list in ChatSection(id: name, rows: list.prefix(200).map { row($0.0, note: $0.1.snippet) }) }
            return
        }
        var groups: [(String, [ChatRow])] = ["Working", "Waiting for you", "Today", "Yesterday", "This week", "Earlier"].map { ($0, []) }
        for chat in listed where showArchived || !chat.archived || live[chat.id]?.state.active == true {
            let item = row(chat)
            let slot = item.state == .working ? 0 : item.state == .waiting ? 1 : calendar.isDateInToday(item.date) ? 2
                : calendar.isDateInYesterday(item.date) ? 3 : now.timeIntervalSince(item.date) < 7 * 86_400 ? 4 : 5
            groups[slot].1.append(item)
        }
        sections = groups.filter { !$0.1.isEmpty }.map { ChatSection(id: $0.0, rows: $0.1) }
    }

    private func queryChanged() {
        searching?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { hits = nil; arrange(); return }
        searching = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let found = try? await index.search(text), !Task.isCancelled else { return }
            hits = found
            arrange()
        }
    }

    // MARK: One chat

    var selectedChat: ChatItem? {
        guard case let .chat(id) = selection else { return nil }
        return chats[id]
    }
    private func selected() {
        loading?.cancel()
        loading = nil
        detail = nil
        guard let chat = selectedChat, chat.agent.hasTranscript else { return }
        loading = Task {
            await loadDetail(chat.id)
            guard !Task.isCancelled else { return }
            loading = nil
            writeSummaries()
        }
    }
    private func loadDetail(_ id: String) async {
        do {
            let value = try await index.chat(id)
            guard !Task.isCancelled, selection == .chat(id) else { return }
            detail = value
            detailState = state(value.chat)
        } catch {
            guard !Task.isCancelled, selection == .chat(id) else { return }
            problem = error.localizedDescription
        }
    }
    private func refreshDetail() async {
        guard let chat = selectedChat, chat.agent.hasTranscript else { return }
        if detail?.chat.messages != chat.messages || detail?.chat.updated != chat.updated { await loadDetail(chat.id) }
        detailState = state(chat)
    }

    // MARK: Summaries

    /// One at a time: the open chat first, then the catch-up list. A chat that
    /// is still working is summarized again at most every 90 seconds.
    private func writeSummaries() {
        guard writer == nil, ChatSummarizer.unavailable == nil else { return }
        writer = Task {
            // Without this, macOS slows a covered window's work to a crawl.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Summarizing chats")
            defer { ProcessInfo.processInfo.endActivity(activity); writer = nil; summarizing = nil }
            while !Task.isCancelled, let id = nextToSummarize() { await summarize(id) }
        }
    }
    private func nextToSummarize() -> String? {
        var wanted: [String] = []
        if case let .chat(id) = selection { wanted.append(id) }
        if selection == .catchUp { wanted += recent.prefix(12).map(\.id) }
        return wanted.first { id in
            guard let chat = chats[id], chat.agent.hasTranscript, chat.messages > 0, summaryProblem[id] == nil else { return false }
            guard let old = summaries[id] else { return true }
            return old.messages != chat.messages && (!state(chat).active || Date().timeIntervalSince(old.made) > 90)
        }
    }
    private func summarize(_ id: String) async {
        summarizing = id
        do {
            let source = try await index.chat(id)
            let summary = try await ChatSummarizer.summarize(source, state: state(source.chat).label)
            try Task.checkCancellation()
            shelf.keep(summary, for: id, known: Set(chats.keys))
            // The list can lag a message behind the chat just read.
            if let known = chats[id], known.messages != source.chat.messages { chats[id] = source.chat }
            arrange()
        } catch is CancellationError {
        } catch { summaryProblem[id] = "The on-device model couldn't summarize this chat." }
    }
    func summarizeAgain() {
        guard case let .chat(id) = selection else { return }
        summaryProblem[id] = nil
        shelf.forget(id)
        writeSummaries()
    }
    func openElsewhere() {
        guard let chat = selectedChat else { return }
        let link: String? = switch chat.agent {
        case .codex: "codex://threads/\(chat.id)"
        case .chatgpt: "https://chatgpt.com/c/\(chat.id)"
        case .claudeWeb: "https://claude.ai/chat/\(chat.id)"
        case .claude: nil
        }
        if let link, let url = URL(string: link) { NSWorkspace.shared.open(url) } else { showClaude() }
    }
    private func showClaude() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
    func showFolder() {
        guard let folder = selectedChat?.cwd, !folder.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: folder, isDirectory: true))
    }
}
