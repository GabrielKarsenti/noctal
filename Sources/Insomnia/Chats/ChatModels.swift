import Foundation

enum ChatAgent: String, Codable, Equatable, Sendable {
    case claude, codex, chatgpt, claudeWeb

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .chatgpt: "ChatGPT"
        case .claudeWeb: "Claude web"
        }
    }
    /// Web chats come from an imported export, which has titles only.
    var hasTranscript: Bool { self == .claude || self == .codex }
}

struct ChatItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let agent: ChatAgent
    let title: String
    let cwd: String
    let project: String
    /// Milliseconds, as the index reports it.
    let updated: Double
    let archived: Bool
    let indexed: Bool
    let messages: Int
    let turn: String
    /// A script ran the agent for a single answer. Only search shows these.
    let oneOff: Bool

    var date: Date { Date(timeIntervalSince1970: updated / 1000) }
}

struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    let seq: Int
    let role: String
    let at: Double?
    let text: String
    var id: Int { seq }
    var fromPerson: Bool { role == "user" }
}

struct ChatDetail: Codable, Equatable, Sendable {
    let chat: ChatItem
    let first: String
    let messages: [ChatMessage]
    let actions: [String]
    let files: [String]
}

struct ChatHit: Codable, Equatable, Sendable {
    let id: String
    let inTitle: Bool
    let count: Int
    let role: String
    let snippet: String
}

struct ChatSummary: Codable, Equatable, Sendable {
    let happened: String
    let now: String
    let next: String
    let made: Date
    /// How many messages the chat had when this was written.
    let messages: Int
}

/// What a running agent process says about its own chat.
struct LiveChat: Equatable, Sendable {
    let state: WorkItem.State
    /// Started with `claude --bg`, so no window or terminal is holding it.
    let background: Bool
}

enum LiveChats {
    private struct Record: Decodable {
        let pid: Int32
        let sessionId: String
        let status: String?
        let kind: String?
        let updatedAt: Double?
    }

    static func claude(
        in folder: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/sessions"),
        isRunning: (Int32) -> Bool = MacMonitor.claudeProcess
    ) -> [String: LiveChat] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var newest: [String: Record] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = LocalMetrics.smallFile(file, max: 128_000),
                  let record = try? JSONDecoder().decode(Record.self, from: data), isRunning(record.pid) else { continue }
            let id = record.sessionId.lowercased()
            if (newest[id]?.updatedAt ?? -1) < (record.updatedAt ?? 0) { newest[id] = record }
        }
        return newest.mapValues { LiveChat(state: MacMonitor.status($0.status ?? ""), background: $0.kind == "bg") }
    }

    static func codex() async -> [String: LiveChat] {
        var found: [String: LiveChat] = [:]
        for file in await AgentActivity.liveCodexRollouts() ?? [] {
            guard let id = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.suffix(36))) else { continue }
            let state: WorkItem.State = switch AgentActivity.codexActivity(in: file) {
            case true: .working
            case false: .finished
            case nil: .unknown
            }
            found[id.uuidString.lowercased()] = LiveChat(state: state, background: false)
        }
        return found
    }

    static func all() async -> [String: LiveChat] {
        async let codex = codex()
        return claude().merging(await codex) { first, _ in first }
    }
}
