import Foundation

struct TrailPoint: Codable, Hashable, Identifiable {
    let agent: AgentName
    let date: Date
    let remaining: Double
    var id: String { "\(agent.rawValue)-\(date.timeIntervalSince1970)" }
}

struct OnPhone: Codable {
    var last: MonitorSnapshot?
    var trail: [TrailPoint] = []
    mutating func update(_ snapshot: MonitorSnapshot) throws {
        if let last, last.captured > snapshot.captured { throw LinkError.expired }
        last = snapshot
        let cutoff = snapshot.captured.addingTimeInterval(-7 * 86_400)
        trail.removeAll { $0.date < cutoff }
        for agent in AgentName.allCases {
            guard let window = snapshot.report(agent).weekly(at: snapshot.captured) else { continue }
            let point = TrailPoint(agent:agent, date:window.measured, remaining:window.remaining)
            if let lastIndex = trail.lastIndex(where: { $0.agent == agent }) {
                let previous = trail[lastIndex]
                if previous.date >= point.date { continue }
                if Int(previous.date.timeIntervalSince1970 / 900) == Int(point.date.timeIntervalSince1970 / 900) {
                    trail.remove(at: lastIndex)
                }
            }
            trail.append(point)
        }
    }
}

/// Deterministic fictional records used for the opt-in walkthrough only.
enum SampleMac {
    static func rule(on: Bool, policy: StopPolicy = .init(codex: .init(remaining: 65, window: 10_080), idleSeconds: 30)) -> MacRule {
        .init(enabled: on, remaining: nil, requiresIdle: false, leaseEnd: nil, policy: policy, power: on ? .on : .off)
    }
    static func update(for chat: String, at now: Date) -> ChatUpdate {
        chat == "sample-1" ? .init(happened: "Codex plotted the cuff pressure readings as a live graph and smoothed out the pump noise.",
                                   now: "The graph works with recorded data. Codex is testing it with the real cuff.",
                                   next: "You need to choose whether the graph shows mmHg or kPa.", made: now)
            : .init(happened: "\(chat == "sample-2" ? "Claude rebuilt the layout so it follows the fold" : "The agent finished the last request") and checked the result on both screen sizes.",
                    now: "Everything asked for is in place and the tests pass.", next: "", made: now)
    }
    private static let apps = ["com.spotify.client": "Spotify", "com.tinyspeck.slackmacgap": "Slack", "com.figma.Desktop": "Figma",
                               "com.openai.codex": "Codex", "com.anthropic.claudefordesktop": "Claude", "com.googlecode.iterm2": "iTerm"]
    static func answer(_ request: SettingsRequest, from current: MacSettings?) -> SettingsReply {
        var settings = current ?? MacSettings(
            keepDisplayAwake: false, presets: [1_800, 3_600, 7_200, 14_400, 28_800, 86_400], defaultPreset: 14_400,
            darkenDisplay: true, lowPowerLidClosed: true, mute: false, pauseDocker: true, freezeOthers: true,
            freezeList: ["com.spotify.client"], agentList: ["com.openai.codex", "com.anthropic.claudefordesktop", "com.googlecode.iterm2"],
            lowPowerFloor: 40, endFloor: 10, thermalRules: true, hotspotName: "Sample iPhone", nudgeSeconds: 90, tmuxTargets: ["work:1.0"],
            launchAtLogin: true, includeTitles: true, reachAway: true)
        let longest = 259_200, before = settings
        if let edit = request.edit { settings.apply(from: edit.old, to: edit.new) }
        let problem = settings.problem(replacing: before, longest: longest)
        if problem != nil { settings = before }
        let taken = settings.freezeList + settings.agentList
        return SettingsReply(settings: settings, listed: taken.map { .init(id: $0, name: apps[$0] ?? $0) },
                             running: apps.map { .init(id: $0.key, name: $0.value) }.sorted { $0.name < $1.name },
                             wouldFreeze: settings.freezeOthers ? apps.filter { !taken.contains($0.key) }.map(\.value).sorted() : [],
                             longest: longest, problem: problem)
    }
    static func example(at now: Date = Date(), idle: Bool = false) -> OnPhone {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-60 * minutes) }
        let cx = PlanWindow(minutes: 10_080, used: idle ? 36 : 26, measured: ago(1),
                            resets: ago(-3*24*60 - 19*60), source: .example)
        let cl = PlanWindow(minutes: 10_080, used: 42, measured: ago(3),
                            resets: ago(-2*24*60 - 6*60), source: .example)
        let session = PlanWindow(minutes: 300, used: 16, measured: ago(3), resets: ago(-144), source: .example)
        func job(_ id: String, _ agent: AgentName, _ title: String, _ active: Bool, _ duration: Double,
                 _ tokens: Int, _ model: String) -> WorkItem {
            .init(id: id, provider: agent, title: title, state: active && !idle ? .working : .finished,
                  updated: ago(active && !idle ? 0 : duration), started: ago(active ? duration : duration + 12),
                  model:model, tokens:tokens, partial:false)
        }
        let c = AgentReport(provider: .codex, windows: [cx], jobs: [
            job("sample-1", .codex, "Cuff pressure graph", true, 12, 48290, "gpt-6"),
            job("sample-3", .codex, "Calibrate the timer", false, 37, 21360, "gpt-6"),
            job("sample-5", .codex, "Retry the Bluetooth connection", false, 160, 64240, "gpt-6"),
            job("sample-7", .codex, "Check dark mode contrast", false, 305, 22580, "gpt-6")
        ], observed:true)
        let a = AgentReport(provider: .claude, windows: [cl,session], jobs: [
            job("sample-2", .claude, "Foldable app layout", true, 7, 31420, "claude-opus-5-6"),
            job("sample-4", .claude, "Review the enclosure fit", false, 79, 31234, "claude-opus-5-6"),
            job("sample-6", .claude, "Polish the app icon", false, 218, 16420, "claude-opus-5-6")
        ], observed:true)
        let report = MonitorSnapshot(version:1, captured:now, codex:c, claude:a,
            rule:rule(on: true), includesTitles:true, offers: .init(summaries: true, settings: true))
        var trail: [TrailPoint] = []
        for (agent,points) in [(AgentName.codex,[100,98,98,96,90,87,86,82,82,80,78,77,idle ? 64 : 74]),
                               (AgentName.claude,[100,98,95,89,86,85,79,79,72,69,64,60,58])] {
            for (n,pct) in points.enumerated() {
                trail.append(TrailPoint(agent:agent,date:ago(Double((points.count-1-n)*360+1)),remaining:Double(pct)))
            }
        }
        return OnPhone(last: report,trail:trail)
    }
}
