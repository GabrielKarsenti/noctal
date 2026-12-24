import SwiftUI

struct ChatsView: View {
    @Bindable var store: ChatStore

    var body: some View {
        NavigationSplitView {
            ChatSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 270, ideal: 320, max: 420)
        } detail: {
            if store.selection == .catchUp || store.selection == nil {
                CatchUpPage(store: store)
            } else {
                ChatPage(store: store)
            }
        }
        .searchable(text: $store.query, placement: .sidebar, prompt: "Search every chat")
        .tint(Color(brand: BrandPalette.sunOnLight))
    }
}

// MARK: Sidebar

private struct ChatSidebar: View {
    @Bindable var store: ChatStore

    var body: some View {
        List(selection: $store.selection) {
            Label("Catch up", systemImage: "sunrise").tag(ChatSelection.catchUp)
            ForEach(store.sections) { section in
                Section(section.id) {
                    ForEach(section.rows) { row in
                        ChatRowView(row: row).tag(ChatSelection.chat(row.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if store.sections.isEmpty, store.loaded, !store.query.isEmpty { ContentUnavailableView.search(text: store.query) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter(store: store) }
    }
}

private struct SidebarFooter: View {
    @Bindable var store: ChatStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let indexing = store.indexing {
                ProgressView(value: Double(indexing.done), total: Double(max(1, indexing.total))) {
                    Text("Reading your chats, \(indexing.done) of \(indexing.total)").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let problem = store.problem {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Picker("Show", selection: $store.filter) {
                    ForEach(ChatFilter.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Spacer()
                Toggle("Archived", isOn: $store.showArchived).toggleStyle(.checkbox)
                    .help("Search always includes archived chats.")
            }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.bar)
    }
}

private struct ChatRowView: View {
    let row: ChatRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if row.state.active { StateDot(state: row.state) }
                Text(row.title).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 4)
                Text(row.date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit().fixedSize()
            }
            ChatByline(agent: row.agent, project: row.project, archived: row.archived).font(.caption)
            if !row.note.isEmpty {
                Text(row.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct ChatByline: View {
    let agent: ChatAgent
    let project: String
    let archived: Bool

    var body: some View {
        Text([agent.name, project, archived ? "Archived" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
}

/// The same sun that shows in the menu bar while the Mac is held awake.
private struct StateDot: View {
    let state: WorkItem.State
    var body: some View {
        Circle().fill(state == .working ? Color(brand: BrandPalette.sun) : Color(brand: BrandPalette.violet))
            .frame(width: 8, height: 8)
            .accessibilityLabel(state.label)
    }
}

private struct StateLabel: View {
    let state: WorkItem.State
    var body: some View {
        HStack(spacing: 5) {
            if state.active { StateDot(state: state) }
            Text(state == .finished ? "Idle" : state.label)
        }.font(.callout).foregroundStyle(.secondary)
    }
}

// MARK: Catch up

private struct CatchUpPage: View {
    let store: ChatStore

    private var headline: String {
        let working = store.recent.count { $0.state == .working }, waiting = store.recent.count { $0.state == .waiting }
        var parts: [String] = []
        if working > 0 { parts.append("\(working) working") }
        if waiting > 0 { parts.append("\(waiting) waiting for you") }
        parts.append("\(store.recent.count) in the last day")
        return parts.joined(separator: ", ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Catch up").font(.largeTitle).fontWeight(.semibold)
                Text(headline).foregroundStyle(.secondary).padding(.bottom, 18)
                if let reason = ChatSummarizer.unavailable {
                    Label(reason, systemImage: "exclamationmark.triangle").font(.callout).padding(.bottom, 14)
                }
                if store.recent.isEmpty, store.loaded {
                    Text("Nothing has happened in the last day. Pick a chat on the left, or search for one.").foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.recent) { row in
                        CatchUpRow(row: row, summary: store.summaries[row.id], writing: store.summarizing == row.id) {
                            store.selection = .chat(row.id)
                        }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 32).padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct CatchUpRow: View {
    let row: ChatRow
    let summary: ChatSummary?
    let writing: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 5) {
                Divider().padding(.bottom, 10)
                HStack(alignment: .firstTextBaseline) {
                    if row.state.active { StateDot(state: row.state) }
                    Text(row.title).font(.headline).lineLimit(1)
                    Spacer()
                    Text(row.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
                ChatByline(agent: row.agent, project: row.project, archived: row.archived).font(.caption)
                if let summary {
                    Text(summary.happened)
                    if !summary.now.isEmpty { Text(summary.now).foregroundStyle(.secondary) }
                    if ChatSummaryText.asks(summary.next) { Text("Next: \(summary.next)").foregroundStyle(.secondary) }
                } else if writing {
                    Text("Summarizing…").foregroundStyle(.tertiary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

enum ChatSummaryText {
    static func asks(_ next: String) -> Bool {
        !next.isEmpty && !next.lowercased().hasPrefix("nothing needed")
    }
}

// MARK: One chat

private struct ChatPage: View {
    let store: ChatStore

    var body: some View {
        if let chat = store.selectedChat {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ChatHeader(chat: chat, state: chat.agent.hasTranscript ? store.detailState : nil,
                               open: store.openElsewhere, folder: store.showFolder)
                    if chat.agent.hasTranscript {
                        SummaryPanel(summary: store.summaries[chat.id], writing: store.summarizing == chat.id,
                                     problem: ChatSummarizer.unavailable ?? store.summaryProblem[chat.id],
                                     outdated: (store.summaries[chat.id]?.messages ?? chat.messages) != chat.messages,
                                     again: store.summarizeAgain)
                        if let detail = store.detail, detail.chat.id == chat.id {
                            Transcript(agent: chat.agent.name, messages: detail.messages)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } else {
                        Text("Noctal only has the title of this chat, from your \(chat.agent.name) export. Open it to read or continue it.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 32).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .id(chat.id)
        } else {
            ContentUnavailableView("This chat is gone", systemImage: "moon.zzz", description: Text("It is no longer on this Mac."))
        }
    }
}

private struct ChatHeader: View {
    let chat: ChatItem
    let state: WorkItem.State?
    let open: () -> Void
    let folder: () -> Void

    private var openLabel: String {
        switch chat.agent {
        case .claude: "Show Claude"
        case .codex: "Open in Codex"
        case .chatgpt: "Open in ChatGPT"
        case .claudeWeb: "Open on claude.ai"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(chat.title).font(.title).fontWeight(.semibold).textSelection(.enabled)
            HStack(spacing: 12) {
                ChatByline(agent: chat.agent, project: chat.project, archived: chat.archived).font(.callout)
                if let state { StateLabel(state: state) }
                Text(chat.date, format: .relative(presentation: .named)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if !chat.cwd.isEmpty { Button("Show folder", action: folder) }
                Button(openLabel, action: open)
            }.controlSize(.small)
        }
    }
}

private struct SummaryPanel: View {
    let summary: ChatSummary?
    let writing: Bool
    let problem: String?
    let outdated: Bool
    let again: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary {
                SummaryLine(label: "What happened", text: summary.happened)
                SummaryLine(label: "Where it stands", text: summary.now)
                if !summary.next.isEmpty { SummaryLine(label: "What's next", text: summary.next) }
            } else if writing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the chat on this Mac…").foregroundStyle(.secondary) }
            } else {
                Text(problem ?? "The summary is next in line.").foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if let summary {
                    Text(writing ? "Updating…" : outdated ? "New messages since this was written" : "Written \(summary.made.formatted(.relative(presentation: .named))) by the model on this Mac")
                } else { Text("Uses Apple's on-device model. Nothing leaves this Mac.") }
                Spacer()
                Button("Summarize again", action: again).buttonStyle(.link).disabled(writing)
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct SummaryLine: View {
    let label: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).fontWeight(.semibold).foregroundStyle(.secondary)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Transcript: View {
    let agent: String
    let messages: [ChatMessage]
    @State private var shown = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Latest messages").font(.headline)
                Spacer()
                if messages.count > shown { Button("Show earlier") { shown += 20 }.buttonStyle(.link).font(.callout) }
            }
            ForEach(messages.suffix(shown)) { message in
                MessageView(name: message.fromPerson ? "You" : agent, text: message.text, fromPerson: message.fromPerson)
            }
        }
    }
}

private struct MessageView: View {
    let name: String
    let text: String
    let fromPerson: Bool
    @State private var expanded = false

    private var long: Bool { text.count > 700 || text.count { $0 == "\n" } > 11 }
    private var styled: AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).fontWeight(.semibold).foregroundStyle(fromPerson ? Color(brand: BrandPalette.sunOnLight) : .secondary)
            Text(styled).textSelection(.enabled).lineLimit(expanded || !long ? nil : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            if long { Button(expanded ? "Show less" : "Show all") { expanded.toggle() }.buttonStyle(.link).font(.caption) }
        }
    }
}
