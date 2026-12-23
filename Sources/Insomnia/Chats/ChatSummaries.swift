import Foundation

/// The saved summaries, shared by the Chats window and the paired iPhone, so a
/// chat that hasn't changed is never summarized twice.
@MainActor @Observable
final class ChatSummaries {
    static let shared = ChatSummaries()
    private(set) var all: [String: ChatSummary] = [:]
    private let file: URL

    init(file: URL = ChatIndex.folder.appending(path: "chat-summaries.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file) {
            all = (try? JSONDecoder().decode([String: ChatSummary].self, from: data)) ?? [:]
        }
    }

    /// `known` drops summaries of chats that are gone, when the caller has the full list.
    func keep(_ summary: ChatSummary, for id: String, known: Set<String>? = nil) {
        all[id] = summary
        if let known { all = all.filter { $0.key == id || known.contains($0.key) } }
        save()
    }
    func forget(_ id: String) { all[id] = nil }

    private func save() {
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
