import SwiftUI

/// The Mac tab: whether the Mac is being kept awake, how much of each plan
/// is left, and what the agents are doing.
struct Dashboard: View {
    let store: PhoneStore
    let value: MonitorSnapshot
    let now: Date

    var body: some View {
        let live = store.isSample || store.isLive(at: now)
        let awake = value.rule.keepsAwake
        SkyPage(title: "Noctal", awake: awake, overcast: !live, refresh: { await store.refresh(force: true) }) {
            ConnectionButton(store: store, live: live)
        } hero: {
            MacHero(store: store, rule: value.rule, captured: value.captured, now: now, live: live)
        } ground: {
            VStack(alignment: .leading, spacing: 34) {
                PlansLeft(store: store, value: value, now: now)
                WorkingNow(store: store, value: value, now: live ? now : value.captured, live: live)
                RecentChats(store: store, jobs: value.allJobs.filter { !$0.state.active }, now: now)
                PageFooter(store: store, captured: value.captured)
            }
            .padding(.top, 8)
        }
    }
}

struct ConnectionButton: View {
    let store: PhoneStore
    let live: Bool

    var body: some View {
        let name = store.isSample ? "Demo" : live ? "Wi-Fi" : store.source == .drive ? "Folder" : "Offline"
        let symbol = store.isSample ? "laptopcomputer" : live ? "wifi" : store.source == .drive ? "folder" : "wifi.slash"
        Button { store.presenting = .settings } label: {
            Label(name, systemImage: symbol).font(.subheadline.weight(.semibold))
                .foregroundStyle(.white).padding(.horizontal, 15).frame(height: 38)
                .glassCapsule()
        }
        .buttonStyle(.plain).frame(minHeight: 44)
        .accessibilityLabel("Connection, \(name)")
    }
}

private struct MacHero: View {
    let store: PhoneStore
    let rule: MacRule
    let captured: Date
    let now: Date
    let live: Bool

    var body: some View {
        SkyHero(awake: rule.keepsAwake, overcast: !live, title: title, message: message) {
            VStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(spacing: 10) { buttons }
                }
                if let note = store.controlNote {
                    Text(note).font(.footnote).foregroundStyle(.white.opacity(0.9))
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if live {
            Button { store.send(rule.keepsAwake ? .turnOff : .turnOn, expecting: rule) } label: {
                Text(rule.keepsAwake ? "Turn off" : "Turn on").lineLimit(1).opacity(store.sending ? 0 : 1)
                    .overlay { if store.sending { ProgressView().tint(Color(hex: 0x0E1A2E)) } }
            }
            .buttonStyle(SkyAction())
            .disabled(!store.allowsControl || store.sending)
            .accessibilityLabel(rule.keepsAwake ? "Turn Noctal off" : "Turn Noctal on")
        } else {
            Button { Task { await store.refresh(force: true) } } label: {
                Text(store.busy ? "Connecting…" : "Reconnect").lineLimit(1)
            }
            .buttonStyle(SkyAction()).disabled(store.busy || store.sending)
        }
        Button { store.presenting = .sleep } label: {
            Text("Stop rule").font(.headline).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 24).frame(minHeight: 50).glassCapsule()
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        if !live { return "Can’t reach your Mac" }
        if rule.power == .restoring { return "Your Mac is changing over" }
        return rule.keepsAwake ? "Your Mac is staying awake" : "Your Mac can sleep"
    }

    private var message: String {
        let conditions = Copy.conditions(rule, now: now)
        if !live {
            return (rule.keepsAwake ? "It was staying awake at " : "It was free to sleep at ") + Copy.soon(captured, now: now) + "."
        }
        if rule.power == .restoring { return "This takes a few seconds." }
        if rule.keepsAwake {
            return conditions.map { "Until \($0)." } ?? "Until you turn it off."
        }
        return conditions.map { "Turn it on to stay awake until \($0)." } ?? "Turn it on to keep it awake."
    }
}

private struct PlansLeft: View {
    let store: PhoneStore
    let value: MonitorSnapshot
    let now: Date
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 26))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 26))
        VStack(alignment: .leading, spacing: 14) {
            Heading("Left this week")
            layout {
                ForEach(AgentName.allCases) { agent in
                    let policy = agent == .codex ? value.rule.selectedPolicy.codex : value.rule.selectedPolicy.claude
                    Button { store.presenting = .account(agent) } label: {
                        PlanLevel(agent: agent, window: value.report(agent).weekly(at: now),
                                  stop: policy?.window == 10_080 ? policy?.remaining : nil, now: now)
                    }
                    .buttonStyle(.plain).accessibilityHint("Shows limits and recent readings")
                }
            }
        }
    }
}

private struct PlanLevel: View {
    let agent: AgentName
    let window: PlanWindow?
    let stop: Int?
    let now: Date

    var body: some View {
        let old = window?.isOld(at: now) == true
        VStack(alignment: .leading, spacing: 2) {
            Text(agent.rawValue).font(.headline).foregroundStyle(agent.tint)
            Text(window?.remainingText ?? "—").font(.system(size: 48, weight: .bold)).tracking(-2)
                .monospacedDigit().foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Level(remaining: window?.remaining, tint: agent.tint, stop: stop)
            Text(caption(old: old)).font(.footnote).foregroundStyle(old ? Color.caution : Color.mist).padding(.top, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(agent.rawValue), \(window.map { $0.remainingText + " left this week" } ?? "no reading"). \(caption(old: old))"
            + (stop.map { ". Stop rule at \($0)%" } ?? ""))
    }

    private func caption(old: Bool) -> String {
        guard let window else { return "No reading yet" }
        if old { return "Read \(Copy.age(window.measured, now: now).lowercased())" }
        guard let reset = window.resets else { return "Read \(Copy.age(window.measured, now: now).lowercased())" }
        return "Resets \(Copy.day(reset, now: now))"
    }
}

private struct WorkingNow: View {
    let store: PhoneStore
    let value: MonitorSnapshot
    let now: Date
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Heading(live ? "Working now" : "Last seen working")
            if value.running.isEmpty {
                Caption(live ? value.completeObservation ? "Codex and Claude are both idle." : "Some activity on your Mac couldn’t be read."
                    : "Nothing was running at the last update.")
            } else {
                ChatRows(store: store, jobs: value.running, now: now, live: live)
                if live && !value.completeObservation { Caption("Some activity on your Mac couldn’t be read.") }
            }
        }
    }
}

private struct RecentChats: View {
    @Bindable var store: PhoneStore
    let jobs: [WorkItem]
    let now: Date

    var body: some View {
        if !jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Heading("Earlier")
                ChatRows(store: store, jobs: store.showRecent || jobs.count < 6 ? jobs : Array(jobs.prefix(4)), now: now, live: true)
                if jobs.count > 5 {
                    Button(store.showRecent ? "Show fewer" : "Show all \(jobs.count)") {
                        withAnimation(.smooth(duration: 0.3)) { store.showRecent.toggle() }
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(Color.ink).frame(minHeight: 44)
                }
            }
        }
    }
}

struct ChatRows: View {
    let store: PhoneStore
    let jobs: [WorkItem]
    let now: Date
    let live: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(jobs) { job in
                Button { store.presenting = .item(job) } label: { ChatRow(job: job, now: now, live: live) }
                    .buttonStyle(.plain)
            }
        }
    }
}

struct ChatRow: View {
    let job: WorkItem
    let now: Date
    let live: Bool

    var body: some View {
        HStack(spacing: 14) {
            StateMark(state: job.state, live: live, tint: job.provider.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.body.weight(.medium)).foregroundStyle(Color.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Text(status).font(.subheadline).foregroundStyle(Color.mist)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        let name = job.provider.rawValue
        switch job.state {
        case .waiting where live: return "\(name) is waiting for you"
        case .working where live: return job.started.map { "\(name) for \(Copy.elapsed(since: $0, at: now))" } ?? name
        case .interrupted: return "\(name) stopped \(Copy.age(job.updated, now: now).lowercased())"
        default: return "\(name), \(Copy.age(job.updated, now: now).lowercased())"
        }
    }
}

struct PageFooter: View {
    let store: PhoneStore
    let captured: Date

    var body: some View {
        VStack(spacing: 6) {
            if store.isSample {
                Text("These chats and numbers are made up.").foregroundStyle(Color.mist)
                Button("Exit demo") { store.unlink() }.fontWeight(.semibold).foregroundStyle(Color.ink).frame(minHeight: 44)
            } else {
                Text("Updated \(Copy.date(captured))").foregroundStyle(Color.mist)
                if let warning = store.lastFailure { Text(warning).foregroundStyle(Color.caution) }
            }
        }
        .font(.footnote).multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }
}
