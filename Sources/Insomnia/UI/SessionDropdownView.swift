import SwiftUI

/// What opens from the sun or moon in the menu bar: one switch, when to stop,
/// and the ways into the rest of Noctal. It edits the same rule as the iPhone.
struct SessionDropdownView: View {
    let manager: SessionManager
    let showSettings: () -> Void
    /// What was just picked, until the manager has it.
    @State private var wanted: StopPolicy?
    @State private var busy = false
    @State private var error: String?

    private var rule: MacRule { PhoneControls(manager: manager, defaults: .standard).rule }

    var body: some View {
        let policy = wanted ?? rule.selectedPolicy
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { manager.isActive }, set: { changePower($0) })) {
                    Text("Keep your Mac awake").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).disabled(busy)
                Text(status(policy)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = error ?? manager.lastError {
                    Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            StopChoices(policy: Binding(get: { policy }, set: { save($0) }), endsAt: manager.session?.stopAt,
                        lengths: manager.config.presets.map { Int($0 / 60) }, usual: Int(manager.config.defaultPreset / 60))
            Divider()
            Toggle(isOn: Binding(get: { manager.config.keepDisplayAwake }, set: {
                error = nil
                manager.setKeepDisplayAwake($0)
            })) {
                Text("Keep the screen on too").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            Divider()
            HStack(spacing: 0) {
                DropdownLink(title: "Usage", symbol: "chart.bar.xaxis") { UsageDashboard.shared.showDashboard() }
                DropdownLink(title: "Chats", symbol: "bubble.left.and.text.bubble.right") { ChatsWindow.shared.show() }
                DropdownLink(title: "iPhone", symbol: "iphone") { MacLink.shared.show() }
                DropdownLink(title: "Settings", symbol: "gearshape", action: showSettings)
            }
        }
        .padding(16)
        .frame(width: 310)
    }

    private func status(_ policy: StopPolicy) -> String {
        guard manager.isActive else { return "Off. Your Mac sleeps as usual." }
        guard let words = policy.words else { return "On until you turn it off." }
        return "On until \(words)." + (policy.thenSleep == true ? " Then your Mac goes to sleep." : "")
    }

    /// Saves each change as it's made. Quick changes in a row end on the last one.
    private func save(_ policy: StopPolicy) {
        var policy = policy
        if policy.isIndefinite { policy.thenSleep = nil }
        error = nil
        wanted = policy
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            while let next = wanted {
                if let rejection = await manager.savePhonePolicy(next) {
                    error = rejection == .invalid ? "Pick a time that’s still ahead." : "That didn’t save. Try again."
                    wanted = nil
                } else if wanted == next { wanted = nil }
            }
            busy = false
        }
    }

    private func changePower(_ on: Bool) {
        error = nil
        busy = true
        let policy = rule.selectedPolicy
        Task { @MainActor in
            if !on {
                _ = await manager.end(reason: .user)
            } else {
                // Rules from before the iPhone app aren't saved as one yet.
                var on = manager.savedPhonePolicy == policy
                if !on { on = await manager.savePhonePolicy(policy) == nil }
                if on { on = await manager.startsWithSavedPhonePolicy() }
                if !on, manager.lastError == nil {
                    error = policy.timing == nil ? "Noctal couldn’t turn on. Try again." : "Pick a time that’s still ahead."
                }
            }
            busy = false
        }
    }
}

/// The conditions that turn Noctal off, the same ones as on the iPhone.
private struct StopChoices: View {
    @Binding var policy: StopPolicy
    let endsAt: Date?
    let lengths: [Int]
    let usual: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Stop when").font(.headline)
            HStack {
                Toggle("Time runs out", isOn: Binding(
                    get: { policy.timing != nil }, set: { policy.timing = $0 ? .duration(minutes: usual) : nil }))
                Spacer()
                if let timing = policy.timing {
                    Menu(label(timing)) {
                        ForEach(lengths, id: \.self) { length in
                            Button(StopPolicy.words(minutes: length)) { policy.timing = .duration(minutes: length) }
                        }
                    }
                    .fixedSize()
                }
            }
            if policy.timing != nil, let endsAt {
                Text("Ends \(endsAt.formatted(.relative(presentation: .named))), at \(endsAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            }
            LimitChoice(agent: .codex, limit: $policy.codex)
            LimitChoice(agent: .claude, limit: $policy.claude)
            Toggle("Claude and Codex finish", isOn: Binding(
                get: { policy.idleSeconds != nil }, set: { policy.idleSeconds = $0 ? 30 : nil }))
            if policy.isIndefinite {
                Text("Nothing picked, so it stays on until you turn it off.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Then put your Mac to sleep", isOn: Binding(
                    get: { policy.thenSleep == true }, set: { policy.thenSleep = $0 ? true : nil }))
                    .padding(.top, 5)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func label(_ timing: StopPolicy.Timing) -> String {
        switch timing {
        case .duration(let minutes): StopPolicy.words(minutes: minutes)
        case .endTime(let end): end.formatted(date: .omitted, time: .shortened)
        }
    }
}

private struct LimitChoice: View {
    let agent: AgentName
    @Binding var limit: StopPolicy.Threshold?

    var body: some View {
        HStack {
            Toggle("\(agent.rawValue) runs low", isOn: Binding(
                get: { limit != nil }, set: { limit = $0 ? .init(remaining: 30, window: 10_080) : nil }))
            Spacer()
            if let current = limit {
                Stepper("\(current.remaining)% left", value: Binding(
                    get: { current.remaining }, set: { limit?.remaining = $0 }), in: 0...95, step: 5)
                    .monospacedDigit()
            }
        }
        .help(limit?.window == 300 ? "Uses your 5-hour limit" : "Uses your weekly limit")
    }
}

private struct DropdownLink: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 16)).frame(height: 20)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
