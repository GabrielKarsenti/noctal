import Foundation

/// Runs the bundled `chats.mjs`, which owns the search index. The index stays
/// in the AI Usage folder on this Mac and is never part of the iPhone feed.
struct ChatIndex: Sendable {
    enum Failure: LocalizedError {
        case missing, message(String)
        var errorDescription: String? {
            switch self {
            case .missing: "Chats need Node.js 24 or later in /opt/homebrew/bin or /usr/local/bin."
            case let .message(text): text
            }
        }
    }
    private struct Problem: Decodable { let error: String }
    private struct List: Decodable { let chats: [ChatItem] }
    private struct Hits: Decodable { let hits: [ChatHit] }
    private struct Step: Decodable { let done: Int?; let total: Int? }

    static var script: URL? {
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["NOCTAL_ANALYTICS"] {
            return URL(fileURLWithPath: folder).appending(path: "chats.mjs")
        }
        #endif
        return Bundle.main.url(forResource: "chats", withExtension: "mjs")
    }
    static var folder: URL {
        if let path = ProcessInfo.processInfo.environment["AI_USAGE_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/AI Usage")
    }

    func list() async throws -> [ChatItem] { try await read(List.self, ["list"]).chats }
    func search(_ text: String) async throws -> [ChatHit] { try await read(Hits.self, ["search", text]).hits }
    func chat(_ id: String) async throws -> ChatDetail { try await read(ChatDetail.self, ["chat", id]) }

    /// Reads whatever changed since last time. The first run covers every chat.
    func update(progress: @escaping @Sendable (Int, Int) -> Void) async throws {
        _ = try await output(["index"]) { line in
            guard let step = try? JSONDecoder().decode(Step.self, from: line), let done = step.done, let total = step.total else { return }
            progress(done, total)
        }
    }

    private func read<Value: Decodable>(_ type: Value.Type, _ arguments: [String]) async throws -> Value {
        let data = try await output(arguments)
        if let problem = try? JSONDecoder().decode(Problem.self, from: data) { throw Failure.message(problem.error) }
        do { return try JSONDecoder().decode(type, from: data) } catch { throw Failure.message("The chat index returned nothing readable.") }
    }

    private func output(_ arguments: [String], line: (@Sendable (Data) -> Void)? = nil) async throws -> Data {
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile),
              let script = Self.script else { throw Failure.missing }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: node)
                process.arguments = ["--disable-warning=ExperimentalWarning", script.path] + arguments
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch { return continuation.resume(throwing: error) }
                var all = Data(), pending = Data()
                while case let part = pipe.fileHandleForReading.availableData, !part.isEmpty {
                    guard let line else { all.append(part); continue }
                    pending.append(part)
                    while let end = pending.firstIndex(of: 10) {
                        line(Data(pending[pending.startIndex..<end]))
                        pending = Data(pending[pending.index(after: end)...])
                    }
                }
                process.waitUntilExit()
                continuation.resume(returning: all)
            }
        }
    }
}
