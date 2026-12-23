import Foundation
import Darwin

/// Reads a bounded number of local files. Only the currently open Codex
/// rollouts and Claude records belonging to a live process can show as active.
actor MacMonitor {
    static let shared = MacMonitor()
    private let home: URL
    private var memo: [URL:(Date,LocalMetrics.Activity)] = [:]
    private var transitions: [URL:(Date,Bool?)] = [:]
    private var desktopInfo: [URL:(Date,Desktop)] = [:]
    /// Which chat each short tag stands for. Stays on this Mac.
    private var chatIDs: [String:String] = [:]
    private let fm = FileManager.default

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    private func recent(_ folder: URL, suffix: String) -> [(URL,Date)]? {
        guard let seq = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey,
                            .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return nil }
        var result: [(URL,Date)] = []
        for case let url as URL in seq where url.pathExtension == suffix {
            guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey,
                            .isRegularFileKey, .isSymbolicLinkKey]),
                  attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                  let date = attrs.contentModificationDate else { continue }
            result.append((url,date))
        }
        return result.sorted { $0.1 > $1.1 }
    }
    private func summary(_ file: URL, modified: Date, kind: AgentName, now: Date) -> LocalMetrics.Activity {
        if let (date,cached) = memo[file], date == modified { return cached }
        let value = kind == .codex ? LocalMetrics.codex(file, now: now) : LocalMetrics.claude(file)
        memo[file] = (modified,value)
        return value
    }
    private func codex(openFiles: [URL]?, show: Bool, now: Date) -> AgentReport {
        let root = home.appending(path: ".codex")
        let folder = root.appending(path: "sessions")
        let items = recent(folder, suffix: "jsonl")
        var observed = openFiles != nil && items != nil
        let open = Set((openFiles ?? []).map { $0.standardizedFileURL.path })
        let names = show ? LocalMetrics.index(root.appending(path: "session_index.jsonl")) : [:]
        var rates: [Int:PlanWindow] = [:]
        var tasks: [WorkItem] = []
        var closed = 0
        var scanned = Set<String>()
        for (url,stamp) in items ?? [] {
            if !url.lastPathComponent.hasPrefix("rollout-") { continue }
            let live = open.contains(url.standardizedFileURL.path)
            if live { scanned.insert(url.standardizedFileURL.path) }
            if !live && (closed >= 12 || now.timeIntervalSince(stamp) > 7 * 86_400) { continue }
            if !live { closed += 1 }
            guard let uuid = UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.suffix(36))) else {
                if live { observed = false }
                continue
            }
            let key = uuid.uuidString.lowercased()
            let value = summary(url, modified: stamp, kind: .codex, now: now)
            for window in value.rates.values where window.isValid(at: now) {
                if (rates[window.minutes]?.measured ?? .distantPast) < window.measured {
                    rates[window.minutes] = window
                }
            }
            var state = value.state
            if live && state == nil {
                if transitions[url]?.0 != stamp { transitions[url] = (stamp,AgentActivity.codexActivity(in: url)) }
                if let running = transitions[url]?.1 { state = running ? .working : .finished }
            }
            if !live && (state == nil || state?.active == true) { state = .interrupted }
            if live && state == nil { observed = false }
            if !(state?.active ?? false) && now.timeIntervalSince(stamp) > 7 * 86_400 { continue }
            let id = LocalMetrics.tag(key,.codex)
            chatIDs[id] = key
            let name = LocalMetrics.title(names[key], agent: .codex, id: id, show: show)
            let when = min(value.stamp ?? stamp, now)
            tasks.append(WorkItem(id: id, provider: .codex, title: name, state: state ?? .unknown,
                                  updated: when, started: value.started, model: value.modelName,
                                  tokens: value.tokenTotal, partial: false))
        }
        if scanned != open { observed = false }
        return report(.codex, Array(rates.values), tasks, observed)
    }

    struct SessionMetadata: Decodable {
        let pid: Int32
        let status: String
        let sessionId: String
        let name: String?
        let updatedAt: Double?
        let promptedAt: Double?
        let statusUpdatedAt: Double?
    }
    struct Desktop: Decodable {
        let cliSessionId: String?
        let title: String?
        let model: String?
        let lastActivityAt: Double?
        let isArchived: Bool?
    }

    static func status(_ value: String) -> WorkItem.State {
        switch value.lowercased() {
        case "running","working","busy","processing","streaming","thinking": .working
        case "waiting","waiting_for_input","waiting_for_permission","needs_input","blocked","permission": .waiting
        case "idle","finished","closed","exited","done": .finished
        default: .unknown
        }
    }

    private func claude(show: Bool, now: Date, verifyProcess: (Int32) -> Bool) -> AgentReport {
        let app = home.appending(path: "Library/Application Support/Claude")
        let root = home.appending(path: ".claude")
        let sessions = root.appending(path: "sessions")
        let files = try? fm.contentsOfDirectory(at: sessions, includingPropertiesForKeys: [.contentModificationDateKey])
        var observed = files != nil
        var active: [String:SessionMetadata] = [:]
        var desktop: [String:Desktop] = [:]
        for file in files ?? [] where file.pathExtension == "json" {
            guard let data = LocalMetrics.smallFile(file, max: 128_000),
                  let record = try? JSONDecoder().decode(SessionMetadata.self, from: data) else {
                if let pid = Int32(file.deletingPathExtension().lastPathComponent), pid > 0 && verifyProcess(pid) {
                    observed = false
                }
                continue
            }
            guard record.pid > 0, verifyProcess(record.pid) else { continue }
            let key = record.sessionId.lowercased()
            if let old = active[key], (old.updatedAt ?? 0) > (record.updatedAt ?? 0) { continue }
            active[key] = record
        }
        for (file, stamp) in (recent(app.appending(path: "claude-code-sessions"), suffix: "json") ?? []).prefix(50) {
            if desktopInfo[file]?.0 != stamp,
               let data = LocalMetrics.smallFile(file),
               let meta = try? JSONDecoder().decode(Desktop.self, from: data) {
                desktopInfo[file] = (stamp,meta)
            }
            guard let entry = desktopInfo[file]?.1, let id = entry.cliSessionId?.lowercased() else { continue }
            if desktop[id] == nil { desktop[id] = entry }
        }
        var filesFor: [String:(URL,Date)] = [:]
        for (file,stamp) in recent(root.appending(path: "projects"), suffix: "jsonl") ?? [] {
            let key = file.deletingPathExtension().lastPathComponent.lowercased()
            guard UUID(uuidString: key) != nil, !file.pathComponents.contains("subagents") else { continue }
            if active[key] == nil && (filesFor.count >= 10 || now.timeIntervalSince(stamp) > 7 * 86_400) { continue }
            if filesFor[key] == nil { filesFor[key] = (file,stamp) }
        }
        var work: [WorkItem] = []
        for key in Set(active.keys).union(filesFor.keys) {
            let live = active[key], meta = desktop[key]
            if live == nil && meta?.isArchived == true { continue }
            let state = live.map { Self.status($0.status) } ?? .finished
            if state == .unknown { observed = false }
            let entry = filesFor[key]
            let metrics = entry.map { summary($0.0, modified: $0.1, kind: .claude, now: now) }
            let date = [entry?.1, LocalMetrics.date(live?.updatedAt), LocalMetrics.date(meta?.lastActivityAt),
                        metrics?.stamp].compactMap { $0 }.max() ?? now
            if !state.active && now.timeIntervalSince(date) > 7 * 86_400 { continue }
            let id = LocalMetrics.tag(key,.claude)
            chatIDs[id] = key
            let name = LocalMetrics.title(live?.name ?? meta?.title, agent: .claude, id: id, show: show)
            work.append(WorkItem(id: id, provider: .claude, title: name, state: state, updated: min(date, now),
                started: LocalMetrics.date(live?.promptedAt ?? live?.statusUpdatedAt),
                model: metrics?.modelName ?? LocalMetrics.model(meta?.model),
                tokens: metrics?.tokenTotal, partial: metrics?.truncated ?? false))
        }
        let plan = LocalMetrics.claudePlan(history: app.appending(path: "plan-usage-history.json"),
            status: home.appending(path: "Library/Application Support/Insomnia/ClaudeUsage.json"), now: now)
        return report(.claude, plan, work, observed)
    }
    private func report(_ kind: AgentName, _ rates: [PlanWindow], _ tasks: [WorkItem], _ observed: Bool) -> AgentReport {
        let sorted = tasks.sorted { $0.updated > $1.updated }
        var seen = Set<String>()
        let distinct = sorted.filter { seen.insert($0.id).inserted }
        let active = distinct.filter { $0.state.active || $0.state == .unknown }
        let done = distinct.filter { !$0.state.active && $0.state != .unknown }.prefix(6)
        return AgentReport(provider: kind, windows: rates.sorted { $0.minutes > $1.minutes },
            jobs: Array((active + done).prefix(128)), observed: observed && active.count <= 128)
    }
    func chatID(for tag: String) -> String? { chatIDs[tag] }

    static func claudeProcess(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        let name = String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)
        return URL(fileURLWithPath: name).lastPathComponent == "claude"
    }

    func read(rule: MacRule, includeTitles: Bool) async -> MonitorSnapshot {
        let observedAt = Date()
        let logs = await AgentActivity.liveCodexRollouts()
        let idle = rule.selectedPolicy.idleSeconds == nil ? nil : await AgentActivity.idleObservation(
            codex: logs, claude: home.appending(path: ".claude/sessions"))
        let now = Date()
        var snapshot = read(rule: rule, includeTitles: includeTitles, logs: logs, now: now, verifyProcess: Self.claudeProcess)
        snapshot.activityMeasured = observedAt
        snapshot.idle = idle
        return snapshot
    }

    func read(rule: MacRule, includeTitles: Bool, logs: [URL]?, now: Date,
              verifyProcess: @Sendable (Int32) -> Bool) -> MonitorSnapshot {
        if memo.count > 128 { memo.removeAll() }
        if transitions.count > 64 { transitions.removeAll() }
        if desktopInfo.count > 100 { desktopInfo.removeAll() }
        if chatIDs.count > 512 { chatIDs.removeAll() }
        let cx = codex(openFiles: logs, show: includeTitles, now: now)
        let cl = claude(show: includeTitles, now: now, verifyProcess: verifyProcess)
        return MonitorSnapshot(version: 1, captured: now, codex: cx, claude: cl,
                               rule: rule, includesTitles: includeTitles)
    }
}
