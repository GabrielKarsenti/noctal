import SwiftUI

struct DetailPage<Content: View, Actions: View>: View {
    let name: String
    let awake: Bool
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) { content() }
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
            }
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { actions() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .foregroundStyle(Color.ink).tint(Color.ink)
        .preferredColorScheme(awake ? .light : .dark)
        .presentationDragIndicator(.visible)
    }
}

extension DetailPage where Actions == EmptyView {
    init(name: String, awake: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.init(name: name, awake: awake, actions: { EmptyView() }, content: content)
    }
}

struct PlanView: View {
    let agent: AgentName
    let snapshot: MonitorSnapshot
    let store: PhoneStore
    let now: Date

    var body: some View {
        let start = now.addingTimeInterval(-7 * 86_400)
        let trail = store.data.trail.filter { $0.agent == agent && $0.date >= start }.sorted { $0.date < $1.date }
        let windows = snapshot.report(agent).windows.filter { $0.isValid(at: now) }.sorted { $0.minutes > $1.minutes }
        let policy = agent == .codex ? snapshot.rule.selectedPolicy.codex : snapshot.rule.selectedPolicy.claude
        DetailPage(name: agent.rawValue, awake: snapshot.rule.keepsAwake) {
            if !store.isSample {
                Button("Refresh usage", systemImage: "arrow.clockwise") { Task { await store.refreshUsage() } }
                    .disabled(store.sending || store.busy)
            }
        } content: {
            if windows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Heading("No current reading")
                    Caption(agent == .codex ? "Start a Codex task on your Mac to record a new limit."
                        : "Check Usage in Claude Desktop on your Mac. Noctal can also read the optional Claude Code status line.")
                }
            }
            ForEach(windows) { window in
                WindowReading(agent: agent, window: window, stop: policy?.window == window.minutes ? policy?.remaining : nil, now: now)
            }
            if trail.count >= 2 {
                VStack(alignment: .leading, spacing: 12) {
                    Heading("Last seven days")
                    BalanceChart(trail: trail, start: start, end: now, height: 170)
                }
            } else {
                Caption("A chart appears here after two readings at least 15 minutes apart.")
            }
            if let note = store.refreshNote { Caption(note) }
        }
    }
}

private struct WindowReading: View {
    let agent: AgentName
    let window: PlanWindow
    let stop: Int?
    let now: Date

    var body: some View {
        let old = window.isOld(at: now)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(window.remainingText).font(.system(size: 64, weight: .bold)).tracking(-3).monospacedDigit()
                        .foregroundStyle(agent.tint)
                    Text(window.minutes == 10_080 ? "left this week" : "left of the \(window.label.lowercased()) limit")
                        .font(.title3).foregroundStyle(Color.mist)
                }
                .accessibilityElement(children: .combine)
                Level(remaining: window.remaining, tint: agent.tint, stop: stop, height: 16)
            }
            if let stop { Fact("Turns off at", "\(stop)% left") }
            if let reset = window.resets { Fact("Resets", Copy.soon(reset, now: now)) }
            Fact("Read", Copy.age(window.measured, now: now), accent: old ? .caution : .ink)
            Fact("Source", window.source.caption)
            if old { Caption("This reading is more than 15 minutes old, so Noctal won’t turn off because of it.") }
        }
    }
}

struct JobView: View {
    let initial: WorkItem
    let store: PhoneStore
    let now: Date

    var body: some View {
        let latest = store.snapshot?.allJobs.first { $0.id == initial.id }
        let job = latest ?? initial
        let live = latest != nil && (store.isSample || store.isLive(at: now))
        DetailPage(name: job.provider.rawValue, awake: store.snapshot?.rule.keepsAwake == true) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    StateMark(state: job.state, live: live, tint: job.provider.tint)
                    Text(live ? job.state.label : "Last seen: \(job.state.label.lowercased())")
                        .font(.headline).foregroundStyle(job.provider.tint)
                }
                Text(job.title).font(.largeTitle.weight(.bold)).tracking(-0.8).fixedSize(horizontal: false, vertical: true)
            }
            ChatSummarySection(store: store, chat: job.id, tint: job.provider.tint, updated: job.updated, live: live, now: now)
            VStack(alignment: .leading, spacing: 14) {
                if let start = job.started, start <= job.updated {
                    if job.state.active && live {
                        Fact("Running for", Copy.elapsed(since: start, at: now))
                    } else {
                        Fact("Took", Copy.elapsed(since: start, at: job.updated))
                    }
                    Fact("Started", Copy.soon(start, now: now))
                }
                Fact(job.state.active ? "Last active" : "Ended", Copy.age(job.updated, now: now))
                if let model = job.model { Fact("Model", Copy.model(model)) }
                if let tokens = job.tokens {
                    Fact(job.partial ? "Tokens in recent log" : "Tokens", tokens.formatted())
                }
            }
            if job.tokens != nil {
                Caption(job.provider == .codex
                    ? "Codex reports a running token total for this chat. Plan limits can change at a different rate."
                    : "Claude Code counts input, cache reads, cache creation and output once per message. Large chats may show only the recent portion of the log.")
            }
            Label("The whole chat stays on your Mac.", systemImage: "laptopcomputer")
                .font(.subheadline).foregroundStyle(Color.mist)
        }
    }
}

struct RuleView: View {
    let store: PhoneStore
    let value: MonitorSnapshot
    let now: Date
    @State private var editing = false

    var body: some View {
        let rule = value.rule
        let live = store.isSample || store.isLive(at: now)
        let policy = rule.selectedPolicy
        let conditions = Copy.conditions(rule, now: now)
        DetailPage(name: "Stop when", awake: rule.keepsAwake) {
            VStack(alignment: .leading, spacing: 10) {
                Text(conditions.map { "Stay awake until \($0)." } ?? "Stay awake until you turn Noctal off.")
                    .font(.title.weight(.bold)).tracking(-0.6).fixedSize(horizontal: false, vertical: true)
                if !live {
                    Caption("From your Mac’s update at \(Copy.soon(value.captured, now: now)).")
                } else if policy.timing != nil || policy.monitorsAgents {
                    Caption(policy.thenSleep == true ? "Your Mac goes to sleep when the first of these happens."
                        : "The first of these to happen ends it. Your Mac’s own sleep settings take over from there.")
                }
            }
            if policy.timing != nil || policy.monitorsAgents {
                VStack(alignment: .leading, spacing: 24) {
                    if let timing = policy.timing { TimeCondition(timing: timing, end: rule.leaseEnd, now: now) }
                    if let codex = policy.codex { LimitCondition(agent: .codex, limit: codex, report: value.codex, now: now) }
                    if let claude = policy.claude { LimitCondition(agent: .claude, limit: claude, report: value.claude, now: now) }
                    if let delay = policy.idleSeconds {
                        IdleCondition(delay: delay, running: value.running.count, idle: idle(live: live))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Button("Change") { editing = true }
                    .buttonStyle(BigAction()).disabled(rule.power == nil || !live)
                if rule.power == nil {
                    Caption("Update Noctal on your Mac to edit its rule from this iPhone.")
                } else if !live {
                    Caption("Reconnect to your Mac to change the rule.")
                }
                Caption("Your iPhone can’t wake a Mac that’s already asleep.")
            }
        }
        .sheet(isPresented: $editing) { RuleEditor(store: store, original: rule) }
    }

    private func idle(live: Bool) -> MonitorSnapshot.IdleObservation? {
        if store.isSample { return value.running.isEmpty ? .idle : .busy }
        let recent = value.activityMeasured.map { (0...45).contains(now.timeIntervalSince($0)) } == true
        return live && recent ? value.idle : nil
    }
}

private struct Condition<Content: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(tint)
                .frame(width: 38, height: 38).background(tint.opacity(0.14), in: .circle).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                content()
                Caption(detail)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TimeCondition: View {
    let timing: StopPolicy.Timing
    let end: Date?
    let now: Date
    var body: some View {
        switch timing {
        case .duration(let minutes):
            Condition(symbol: "timer", tint: .ink, title: "After \(Copy.minutes(minutes))",
                      detail: end.map { "Ends at \(Copy.soon($0, now: now))" } ?? "Counts from when you turn it on") {}
        case .endTime(let date):
            Condition(symbol: "clock", tint: .ink, title: "At \(Copy.soon(end ?? date, now: now))",
                      detail: (end ?? date) > now ? "In \(Copy.elapsed(since: now, at: end ?? date))" : "This time has passed") {}
        }
    }
}

private struct LimitCondition: View {
    let agent: AgentName
    let limit: StopPolicy.Threshold
    let report: AgentReport
    let now: Date
    var body: some View {
        let window = report.windows.first { $0.minutes == limit.window }
        Condition(symbol: "gauge.with.dots.needle.33percent", tint: agent.tint,
                  title: "\(agent.rawValue) has \(limit.remaining)% left", detail: detail(window)) {
            Level(remaining: window?.remaining, tint: agent.tint, stop: limit.remaining, height: 10)
        }
    }
    private func detail(_ window: PlanWindow?) -> String {
        let period = limit.window == 300 ? "the 5-hour limit" : "the week"
        guard let window else { return "No reading for \(period) yet" }
        let left = "\(window.remainingText) of \(period) left"
        if window.source == .example || window.backsRule == true || window.isActionable(at: now) { return left }
        return window.isOld(at: now) ? "\(left), read \(Copy.age(window.measured, now: now).lowercased())" : "\(left), for display only"
    }
}

private struct IdleCondition: View {
    let delay: Int
    let running: Int
    let idle: MonitorSnapshot.IdleObservation?
    var body: some View {
        Condition(symbol: "zzz", tint: .ink, title: "Claude and Codex finish", detail: detail) {}
    }
    private var detail: String {
        switch idle {
        case .idle: "Both are idle"
        case .busy: running == 0 ? "Still busy" : running == 1 ? "1 chat is still open" : "\(running) chats are still open"
        case .unavailable, nil: "Activity can’t be checked right now"
        }
    }
}
