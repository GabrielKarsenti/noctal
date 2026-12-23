import Foundation

/// Asks Codex and Claude how much of each plan is left, when the phone is
/// opened. The bundled collector does the asking with the sign-ins already on
/// this Mac and saves percentages only. Asking doesn't use any of the plan.
@MainActor
final class LiveUsage {
    typealias Collector = @Sendable () async -> Data?
    private struct Outcome: Decodable { let codex, claude: Bool }

    private(set) var check: MonitorSnapshot.UsageCheck?
    private var windows: [AgentName: [PlanWindow]] = [:]
    private var asked: Date?
    private let folder: URL
    private let collect: Collector

    init(folder: URL = ChatIndex.folder, collect: @escaping Collector = LiveUsage.runCollector) {
        self.folder = folder
        self.collect = collect
    }

    /// Opening the phone app twice in a row asks once.
    func refresh(now: Date = Date(), done: @escaping @MainActor () -> Void = {}) {
        guard check?.running != true, now.timeIntervalSince(asked ?? .distantPast) >= 30 else { return }
        asked = now
        check = .init(running: true, failed: check?.failed ?? [])
        Task {
            let outcome = await collect().flatMap { try? JSONDecoder().decode(Outcome.self, from: $0) }
            load()
            check = .init(running: false, failed: [(AgentName.codex, outcome?.codex), (.claude, outcome?.claude)]
                .filter { $0.1 != true }.map(\.0))
            done()
        }
    }

    func load() {
        windows[.codex] = LocalMetrics.smallFile(folder.appending(path: "account.json")).map(Self.codex) ?? []
        windows[.claude] = LocalMetrics.smallFile(folder.appending(path: "claude-limits.json"), max: 32_768).map(Self.claude) ?? []
    }

    /// Shows the newest reading of each limit. Only the phone's copy changes:
    /// the stop rule keeps judging the readings it always has.
    func apply(to snapshot: inout MonitorSnapshot) {
        let now = snapshot.captured
        for agent in AgentName.allCases {
            var report = snapshot.report(agent)
            for var reading in windows[agent] ?? [] where reading.isValid(at: now) {
                if let index = report.windows.firstIndex(where: { $0.minutes == reading.minutes }) {
                    guard report.windows[index].measured < reading.measured else { continue }
                    reading.backsRule = report.windows[index].isActionable(at: now) ? true : nil
                    report.windows[index] = reading
                } else { report.windows.append(reading) }
            }
            report.windows.sort { $0.minutes > $1.minutes }
            if agent == .codex { snapshot.codex = report } else { snapshot.claude = report }
        }
        snapshot.usageCheck = check
    }

    nonisolated static func codex(_ data: Data) -> [PlanWindow] {
        guard let record = LocalMetrics.json(data), let measured = LocalMetrics.date(record["updatedAt"]),
              let limits = record["limits"] as? [String: Any],
              let plan = (limits["rateLimitsByLimitId"] as? [String: Any])?["codex"] as? [String: Any]
                ?? limits["rateLimits"] as? [String: Any], plan["limitId"] as? String ?? "codex" == "codex" else { return [] }
        return ["primary", "secondary"].compactMap { name in
            guard let window = plan[name] as? [String: Any], let minutes = window["windowDurationMins"] as? Int else { return nil }
            return reading(minutes, window["usedPercent"], window["resetsAt"], measured)
        }
    }
    nonisolated static func claude(_ data: Data) -> [PlanWindow] {
        guard let record = LocalMetrics.json(data), let measured = LocalMetrics.date(record["updatedAt"]),
              let usage = record["usage"] as? [String: Any] else { return [] }
        return [("five_hour", 300), ("seven_day", 10_080)].compactMap { name, minutes in
            guard let window = usage[name] as? [String: Any] else { return nil }
            return reading(minutes, window["utilization"], window["resets_at"], measured)
        }
    }
    private nonisolated static func reading(_ minutes: Int, _ used: Any?, _ resets: Any?, _ measured: Date) -> PlanWindow? {
        guard minutes > 0, let used = used as? Double, (0...100).contains(used), let resets = LocalMetrics.date(resets), resets > measured,
              resets.timeIntervalSince(measured) <= Double(minutes) * 60 + 300 else { return nil }
        return PlanWindow(minutes: minutes, used: used, measured: measured, resets: resets, source: .account)
    }

    nonisolated static func runCollector() async -> Data? {
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: FileManager.default.isExecutableFile),
              let script = Bundle.main.url(forResource: "collector", withExtension: "mjs") else { return nil }
        let result = try? await CancellableCommand().run(node, ["--disable-warning=ExperimentalWarning", script.path, "limits"], timeout: 30)
        return result.map { Data($0.stdout.utf8) }
    }
}
