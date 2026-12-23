import SwiftUI

struct SessionDropdownView: View {
    let manager: SessionManager
    let showSettings: () -> Void
    @State private var indefinite = true
    @AppStorage("weeklyCodexRemaining") private var target = 35
    @AppStorage("sleepEarlyWhenBothIdle") private var waitForBoth = true
    private var ruleApplied: Bool {
        manager.session?.stopPolicy == nil && manager.session?.codexLimit == 100 - target && manager.session?.waitsForAgents == waitForBoth
    }
    @State private var custom = ""
    @State private var busy = false
    @State private var error: String?
    @State private var overview = false
    @State private var hotspotSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Noctal").font(.headline)
                Spacer()
                Picker("Power", selection: Binding(
                    get: { manager.isActive },
                    set: { enabled in changePower(enabled) }
                )) {
                    Text("On").tag(true)
                    Text("Off").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 116)
            }
            HStack {
                Button { UsageDashboard.shared.showDashboard() } label: {
                    Label("Usage dashboard", systemImage: "chart.bar.xaxis")
                }.buttonStyle(.link)
                Spacer()
                Button("Summary") { overview = true }
                    .popover(isPresented: $overview, arrowEdge: .trailing) {
                        let usage = UsageDashboard.shared
                        VStack {
                            QuotaSummary(summary: usage.usageSummary, busy: usage.refreshing)
                                .id(usage.usageSummary?.generatedAt).fixedSize()
                            Button("Refresh usage") { usage.refreshMenu() }.disabled(usage.refreshing)
                        }.padding(10)
                    }
            }
            if manager.session?.stopPolicy != nil {
                Text(manager.remainingText)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let end = manager.session?.stopAt {
                    Text("Ends by " + end.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if manager.isActive {
                HStack {
                    Text(manager.session?.codexLimit != nil ? "Sleep when" : manager.session?.waitsForAgents == true ? "Waiting for" : "Time remaining").foregroundStyle(.secondary)
                    Spacer()
                    Text(manager.session?.codexLimit.map {
                        manager.session?.waitsForAgents == true
                            ? "\(100 - $0)% left or both idle"
                            : "\(100 - $0)% Codex left"
                    } ?? (manager.session?.waitsForAgents == true ? "Codex and Claude" :
                         manager.session?.isIndefinite == true ? "Indefinite" : manager.countdownText))
                        .monospacedDigit()
                        .fontWeight(.medium)
                }
                .font(.callout)
            }
            Toggle(isOn: Binding(
                get: { manager.config.keepDisplayAwake },
                set: { enabled in
                    error = nil
                    manager.setKeepDisplayAwake(enabled)
                }
            )) {
                Text("Keep display awake")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Prevent idle display sleep while Noctal is On. The built-in panel goes dark when you close the lid and brightens when you reopen it.")
            Divider()
            if !manager.isActive, manager.savedPhonePolicy != nil {
                Button("Start with saved iPhone rule") {
                    busy = true
                    Task {
                        if !(await manager.startsWithSavedPhonePolicy()) {
                            error = "Check the saved iPhone rule and its end time."
                        }
                        busy = false
                    }
                }
            }
            Button {
                indefinite = true
                custom = ""
                error = nil
                if manager.isActive { applyDuration(nil) }
            } label: {
                HStack {
                    Image(systemName: indefinite && manager.session?.stopPolicy == nil && manager.session?.codexLimit == nil && manager.session?.waitsForAgents != true ? "largecircle.fill.circle" : "circle")
                    Text("Indefinite")
                    Spacer()
                    Image(systemName: "infinity").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: waitForAgents) {
                HStack {
                    Image(systemName: manager.session?.waitsForAgents == true && manager.session?.codexLimit == nil ? "largecircle.fill.circle" : "circle")
                    Text("Keep awake until Codex and Claude are done")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 5) {
                Stepper("Sleep at \(target)% Codex left", value: $target, in: 0...99)
                    .monospacedDigit()
                Toggle("Or when Codex and Claude finish", isOn: $waitForBoth)
                    .toggleStyle(.checkbox).font(.callout)
                if manager.session?.codexLimit != nil && manager.session?.waitsForAgents == true {
                    Text(manager.agentGateText ?? "Sleep early after 30 seconds idle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(manager.weeklyUsage.map { "Weekly · \(PlanWindow.percent(100 - $0)) left" } ?? "Awaiting weekly reading")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(ruleApplied ? "Enabled ✓" : "Enable") {
                        error = nil
                        busy = true
                        custom = ""
                        indefinite = true
                        Task { @MainActor in
                            await manager.sleepAtCodexRemaining(target, orAgentsIdle: waitForBoth)
                            await manager.pollCodexUsage()
                            busy = false
                        }
                    }
                    .disabled(ruleApplied)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Custom duration").font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    TextField("e.g. 30m, 2h, 1d 3h", text: $custom)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submitCustom)
                    Button("Apply", action: submitCustom)
                }
                Text("Numbers alone are minutes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = error ?? manager.lastError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button { MacLink.shared.show() } label: {
                HStack {
                    Image(systemName: "iphone")
                    Text("Noctal for iPhone")
                    Spacer()
                    Text(MacLink.shared.pair == nil ? "Pair…" : "Sharing")
                        .font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { hotspotSetup = true } label: {
                HStack {
                    Image(systemName: "personalhotspot")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iPhone hotspot")
                        Text(manager.config.hotspotSSID.isEmpty ? "Set up automatic fallback…" : "\(manager.config.hotspotSSID) · while On")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            HStack {
                Text(busy ? "Updating…" : manager.isActive ? "On" : "Off")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Settings…", action: showSettings).buttonStyle(.link)
            }
        }
        .padding(16)
        .frame(width: 310)
        .disabled(busy)
        .sheet(isPresented: $hotspotSetup) { HotspotSetupView(manager: manager) }
        .onAppear {
            if let session = manager.session {
                if let limit = session.codexLimit { target = 100 - limit; waitForBoth = session.waitsForAgents }
                indefinite = session.renewsLease
                if !indefinite { custom = "\(max(1, Int(session.remaining(at: Date()) / 60)))m" }
            }
        }
    }

    private func waitForAgents() {
        error = nil
        busy = true
        Task { @MainActor in
            await manager.keepAwakeUntilAgentsFinish()
            busy = false
        }
    }

    private func parsedDuration() -> TimeInterval? {
        guard let seconds = DurationParser.seconds(from: custom), seconds <= manager.config.maxDuration else {
            error = "Enter a duration from 1 minute to \(SessionMath.formatRemaining(manager.config.maxDuration)), such as 30m or 2h."
            return nil
        }
        return seconds
    }

    private func submitCustom() {
        guard let duration = parsedDuration() else { return }
        indefinite = false
        error = nil
        if manager.isActive { applyDuration(duration) }
    }

    private func applyDuration(_ duration: TimeInterval?) {
        busy = true
        Task { @MainActor in
            await manager.setDuration(duration)
            indefinite = manager.session?.isIndefinite ?? indefinite
            busy = false
        }
    }

    private func changePower(_ enabled: Bool) {
        var duration: TimeInterval = 300
        if enabled && !indefinite {
            guard let parsed = parsedDuration() else { return }
            duration = parsed
        } else if enabled && !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            // Typing a duration and then clicking On also commits the field.
            guard let parsed = parsedDuration() else { return }
            duration = parsed
            indefinite = false
        }
        error = nil
        busy = true
        Task { @MainActor in
            if enabled {
                await manager.start(duration: duration, indefinite: indefinite)
            } else {
                _ = await manager.end(reason: .user)
            }
            busy = false
        }
    }
}
