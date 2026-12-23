import Foundation
import CryptoKit
import Darwin

/// Local parsers read usage fields and session metadata only. Keep data reduced
/// here so neither the mobile transport nor the folder can encode a transcript.
enum LocalMetrics {
    private static let maxRecord = 2 * 1024 * 1024
    static func date(_ input: Any?) -> Date? {
        if let string = input as? String {
            return (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                ?? (try? Date(string, strategy: Date.ISO8601FormatStyle()))
        }
        guard let value = input as? Double, value.isFinite, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
    }
    static func tag(_ id: String, _ provider: AgentName) -> String {
        SHA256.hash(data: Data((provider.rawValue + ":" + id).utf8))
            .prefix(9).map { String(format: "%02x", $0) }.joined()
    }
    static func title(_ title: String?, agent: AgentName, id: String, show: Bool) -> String {
        let fallback = "\(agent.rawValue) chat \(id.prefix(4).uppercased())"
        guard show, let title else { return fallback }
        let line = title.prefix(240).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, !["/Users/", "file://", "https://", "http://", "sk-", "Bearer ", "-----BEGIN",
                              "api_key", "password=", "xoxb-", "ghp_"].contains(where: { line.localizedCaseInsensitiveContains($0) })
        else { return fallback }
        return line.count > 84 ? String(line.prefix(83)) + "…" : line
    }
    static func model(_ raw: String?) -> String? {
        guard let raw, raw.range(of: #"^(?:claude|gpt|o[1-9]|codex)[a-zA-Z0-9.\-_ ]{0,72}$"#,
                                 options: .regularExpression) != nil else { return nil }
        return raw
    }
    static func smallFile(_ url: URL, max: Int = 2_097_152) -> Data? {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              v.isRegularFile == true, v.isSymbolicLink != true, let count = v.fileSize, count <= max,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= max else { return nil }
        return data
    }
    static func json(_ data: Data) -> [String:Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String:Any]
    }
    static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Limit the amount fetched from very large transcripts. In particular, don't
    /// split a multi-gigabyte file into a collection of all messages.
    static func tail(_ file: URL, bytes limit: Int) -> (Data,Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd() else { return nil }
        let start = length > limit ? length - UInt64(limit) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              var data = try? handle.read(upToCount: limit) else { return nil }
        if start > 0 {
            guard let newline = data.firstIndex(of: 10) else { return (Data(), true) }
            data.removeSubrange(..<data.index(after: newline))
        }
        return (data, start > 0)
    }
    static func lines(_ data: Data, _ callback: (Data.SubSequence) -> Void) {
        // use memchr-backed Data search, skipping transcript bodies as whole ranges
        var lower = data.startIndex
        while lower < data.endIndex {
            let upper = data.range(of: Data([10]), in: lower..<data.endIndex)?.lowerBound ?? data.endIndex
            if upper > lower && upper - lower <= maxRecord { callback(data[lower..<upper]) }
            lower = upper + 1
        }
    }
    static func index(_ file: URL) -> [String:String] {
        guard let (data, _) = tail(file, bytes: 3 * 1_024 * 1_024) else { return [:] }
        var names: [String:String] = [:]
        lines(data) { line in
            guard let record = json(line), let id = record["id"] as? String,
                  let name = record["thread_name"] as? String else { return }
            names[id] = name
        }
        return names
    }

    struct Activity {
        var stamp: Date?
        var started: Date?
        var state: WorkItem.State?
        var tokenTotal: Int?
        var modelName: String?
        var truncated = false
        var rates: [Int:PlanWindow] = [:]
    }

    static func codex(_ file: URL, now: Date) -> Activity {
        var activity = Activity()
        guard let (data, _) = tail(file, bytes: 4 * 1_024 * 1_024) else { return activity }
        let wanted = ["\"event_msg\"", "\"turn_context\""].map { Data($0.utf8) }
        lines(data) { line in
            guard wanted.contains(where: { line.prefix(180).range(of: $0) != nil }),
                  let record = json(line), let payload = record["payload"] as? [String:Any],
                  let time = date(record["timestamp"]), time <= now.addingTimeInterval(120) else { return }
            if record["type"] as? String == "turn_context" {
                activity.modelName = model(payload["model"] as? String)
                return
            }
            guard record["type"] as? String == "event_msg" else { return }
            activity.stamp = time
            switch payload["type"] as? String {
            case "task_started", "turn_started":
                activity.state = .working
                activity.started = time
            case "task_complete", "turn_complete": activity.state = .finished
            case "turn_aborted", "task_aborted": activity.state = .interrupted
            case "token_count":
                if let info = payload["info"] as? [String:Any],
                   let total = info["total_token_usage"] as? [String:Any],
                   let n = total["total_tokens"] as? Int, n >= 0 { activity.tokenTotal = n }
                guard let limits = payload["rate_limits"] as? [String:Any],
                      limits["limit_id"] as? String == "codex" else { return }
                for key in ["primary", "secondary"] {
                    guard let window = limits[key] as? [String:Any],
                          let minutes = window["window_minutes"] as? Int,
                          let used = window["used_percent"] as? Double,
                          let resets = date(window["resets_at"]), resets > time,
                          resets.timeIntervalSince(time) <= Double(minutes) * 60 + 300 else { continue }
                    let sample = PlanWindow(minutes: minutes, used: used, measured: time,
                                            resets: resets, source: .rollout)
                    if sample.isValid(at: now) { activity.rates[minutes] = sample }
                }
            default: break
            }
        }
        return activity
    }

    /// Claude often writes one assistant record per content block. Count each
    /// message once, taking the final usage record for that message ID.
    static func claude(_ file: URL) -> Activity {
        var activity = Activity()
        guard let (data, truncated) = tail(file, bytes: 12 * 1_024 * 1_024) else { return activity }
        activity.truncated = truncated
        var messages: [String:Int] = [:]
        let needle = Data("\"assistant\"".utf8)
        lines(data) { line in
            guard line.prefix(512).range(of: needle) != nil, let record = json(line),
                  record["type"] as? String == "assistant",
                  let message = record["message"] as? [String:Any],
                  let id = message["id"] as? String,
                  let usage = message["usage"] as? [String:Any] else { return }
            activity.stamp = date(record["timestamp"]) ?? activity.stamp
            activity.modelName = model(message["model"] as? String) ?? activity.modelName
            var count = 0
            for field in ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"] {
                guard let value = usage[field] as? Int, (0...10_000_000_000).contains(value) else { continue }
                count += value
            }
            if count > 0 { messages[id] = count }
        }
        if !messages.isEmpty { activity.tokenTotal = messages.values.reduce(0, +) }
        return activity
    }

    /// Claude Desktop records sparse history samples. These are historical
    /// readings with no documented reset time. Prefer the official Code feed.
    static func claudePlan(history: URL, status: URL, now: Date) -> [PlanWindow] {
        var windows: [Int:PlanWindow] = [:]
        if let data = smallFile(history), let samples = json(data)?["samples"] as? [[String:Any]] {
            let valid = samples.compactMap { item -> (Date, [String:Any])? in
                guard let date = date(item["t"]), date <= now.addingTimeInterval(120) else { return nil }
                return (date,item)
            }
            let org = valid.max { $0.0 < $1.0 }?.1["org"] as? String
            for (time, row) in valid where row["org"] as? String == org {
                guard let usage = row["u"] as? [String:Any] else { continue }
                for (field, minutes) in [("fh",300),("sd",10_080)] {
                    guard let used = usage[field] as? Double else { continue }
                    let window = PlanWindow(minutes: minutes, used: used, measured: time,
                                            resets: nil, source: .desktop)
                    if window.isValid(at: now), (windows[minutes]?.measured ?? .distantPast) < time {
                        windows[minutes] = window
                    }
                }
            }
        }
        // A timestamped observation from the Desktop Usage panel is independent
        // of its sparse history file. Never advance measurement time on refresh.
        let panel = status.deletingLastPathComponent().appending(path: "ClaudeDesktopReading.json")
        var newest = windows.mapValues { $0.measured }
        for (file, source) in [(panel, PlanWindow.Source.desktop), (status, .statusLine)] {
            guard let data = smallFile(file, max: 8192), let object = json(data),
                  let when = date(object["measured"]), when <= now.addingTimeInterval(120),
                  let rates = object["rate_limits"] as? [String:Any] else { continue }
            for (key, minutes) in [("five_hour",300), ("seven_day",10_080)] {
                guard let row = rates[key] as? [String:Any],
                      let used = row["used_percentage"] as? Double, let reset = date(row["resets_at"]),
                      (0...100).contains(used), reset > when,
                      reset.timeIntervalSince(when) <= Double(minutes * 60 + 300),
                      (newest[minutes] ?? .distantPast) <= when else { continue }
                newest[minutes] = when
                let exact = PlanWindow(minutes: minutes, used: used, measured: when, resets: reset, source: source)
                windows[minutes] = exact.isValid(at: now) ? exact : nil
            }
        }
        // The existing analytics cache contains plan percentages, never sign-in data.
        let cache = status.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path:"AI Usage/claude-limits.json")
        if let bytes = smallFile(cache, max: 32768), let record = json(bytes),
           let measured = date(record["updatedAt"]), measured <= now.addingTimeInterval(120),
           let usage = record["usage"] as? [String:Any] {
            for (field, minutes) in [("five_hour",300), ("seven_day",10080)] {
                guard windows[minutes]?.isActionable(at: now) != true,
                      let row = usage[field] as? [String:Any],
                      let used = row["utilization"] as? Double, (0...100).contains(used),
                      let reset = date(row["resets_at"]), reset > measured,
                      reset.timeIntervalSince(measured) <= Double(minutes * 60 + 300),
                      measured > (newest[minutes] ?? .distantPast) else { continue }
                let reading = PlanWindow(minutes: minutes, used: used, measured: measured,
                                         resets: reset, source: .account)
                windows[minutes] = reading.isValid(at: now) ? reading : nil
            }
        }
        return windows.values.sorted { $0.minutes > $1.minutes }
    }
}
