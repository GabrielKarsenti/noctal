import Foundation

actor CodexUsage {
    static let shared = CodexUsage()
    static func currentUsedPercent() async -> Double? {
        await shared.latest()
    }
    struct Reading: Sendable {
        let date: Date
        let percent: Double
        let reset: Date
    }
    private var cache: [URL: (Date, Reading?)] = [:]

    func latest() -> Double? {
        let now = Date()
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var next: [URL: (Date, Reading?)] = [:]
        for case let file as URL in files where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("rollout-") {
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) < 7 * 86400 else { continue }
            if let entry = cache[file], entry.0 == modified {
                next[file] = entry
            } else {
                next[file] = (modified, Self.read(file))
            }
        }
        cache = next
        guard let newest = next.values.compactMap({ $0.1 }).max(by: { $0.date < $1.date }),
              newest.reset > now, (0...900).contains(now.timeIntervalSince(newest.date)) else { return nil }
        return newest.percent
    }

    static func read(_ file: URL) -> Reading? {
        let marker = Data("\"rate_limits\"".utf8)
        return LatestLogEvent.find(in: file, budget: 16 * 1024 * 1024) { line, oversized in
            guard !oversized, line.range(of: marker) != nil,
                  let event = LocalMetrics.json(line),
                  event["type"] as? String == "event_msg",
                  let payload = event["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any],
                  limits["limit_id"] as? String == "codex",
                  let date = LocalMetrics.date(event["timestamp"]),
                  let window = ["primary", "secondary"].compactMap({ limits[$0] as? [String: Any] }).first(where: { $0["window_minutes"] as? Int == 10080 }),
                  let percent = window["used_percent"] as? NSNumber,
                  CFGetTypeID(percent) != CFBooleanGetTypeID(), (0...100).contains(percent.doubleValue),
                  let reset = LocalMetrics.date(window["resets_at"]), reset > date,
                  reset.timeIntervalSince(date) <= 7 * 86_400 + 300 else { return nil }
            return Reading(date: date, percent: percent.doubleValue, reset: reset)
        }
    }
}
