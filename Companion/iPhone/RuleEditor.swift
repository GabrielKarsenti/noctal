import SwiftUI

struct RuleEditor: View {
    let store: PhoneStore
    @Environment(\.dismiss) private var dismiss
    @State private var original: MacRule
    @State private var policy: StopPolicy
    @State private var duration = 60
    @State private var endTime = Date().addingTimeInterval(3600)
    @State private var absoluteTime = false
    @State private var submitted = false

    init(store: PhoneStore, original: MacRule) {
        self.store = store
        _original = State(initialValue: original)
        _policy = State(initialValue: original.selectedPolicy)
        switch original.selectedPolicy.timing {
        case .duration(let minutes): _duration = State(initialValue: minutes)
        case .endTime(let date):
            _absoluteTime = State(initialValue: true)
            _endTime = State(initialValue: date)
        case nil: break
        }
    }

    private var maxMinutes: Int { max(1, original.maxDurationMinutes ?? 43_200) }
    private var changedOnMac: Bool { store.snapshot?.rule != original }
    private var validTiming: Bool {
        guard let timing = policy.timing, policy.timing != original.selectedPolicy.timing else { return true }
        let interval = timing.deadline(from: Date()).timeIntervalSinceNow
        return interval > 0 && interval <= Double(maxMinutes) * 60
    }

    var body: some View {
        NavigationStack {
            Form {
                timeSection
                LimitSection(agent: .codex, limit: $policy.codex)
                LimitSection(agent: .claude, limit: $policy.claude)
                Section {
                    Toggle(isOn: Binding(get: { policy.idleSeconds != nil }, set: { policy.idleSeconds = $0 ? 30 : nil })) {
                        ConditionLabel("Codex and Claude are idle", symbol: "zzz", tint: .ink)
                    }
                    if policy.idleSeconds != nil {
                        Stepper("For \(policy.idleSeconds ?? 30) seconds", value: Binding(
                            get: { policy.idleSeconds ?? 30 }, set: { policy.idleSeconds = $0 }
                        ), in: 10...3600, step: 5)
                    }
                } footer: {
                    Text(policy.isIndefinite ? "With nothing on, your Mac stays awake until you turn Noctal off."
                        : "The first one to happen ends it.")
                }
                .listRowBackground(Color.raised).listRowSeparator(.hidden)
                notes
            }
            .scrollContentBackground(.hidden).background(Color.ground.ignoresSafeArea())
            .navigationTitle("Stay awake until").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        submitted = true
                        store.send(.saveRule, policy: policy, expecting: original)
                    }
                    .disabled(!store.allowsControl || store.sending || changedOnMac || !policy.valid ||
                              !validTiming || policy == original.selectedPolicy)
                }
            }
            .onChange(of: absoluteTime) { updateTime() }
            .onChange(of: duration) { updateTime() }
            .onChange(of: endTime) { updateTime() }
            .onChange(of: store.sending) { _, sending in
                if !sending && submitted {
                    if store.snapshot?.rule.policy == policy { dismiss() }
                    submitted = false
                }
            }
        }
        .tint(Color.codexBlue)
        .preferredColorScheme(original.keepsAwake ? .light : .dark)
    }

    private var timeSection: some View {
        Section {
            Toggle(isOn: Binding(get: { policy.timing != nil }, set: { policy.timing = $0 ? selectedTime : nil })) {
                ConditionLabel("Time runs out", symbol: "timer", tint: .ink)
            }
            if policy.timing != nil {
                Picker("Time", selection: $absoluteTime) {
                    Text("For a while").tag(false)
                    Text("Until a time").tag(true)
                }
                .pickerStyle(.segmented)
                if absoluteTime {
                    DatePicker("Ends", selection: $endTime, displayedComponents: [.date, .hourAndMinute])
                } else {
                    DurationChoices(minutes: $duration, limit: maxMinutes)
                }
            }
            if !validTiming {
                Text("Choose a time within the next \(Copy.minutes(maxMinutes)).").foregroundStyle(Color.caution)
            }
        }
        .listRowBackground(Color.raised).listRowSeparator(.hidden)
    }

    @ViewBuilder private var notes: some View {
        if changedOnMac || !store.allowsControl || store.controlNote != nil {
            Section {
                if let note = store.controlNote { Text(note) }
                if changedOnMac && !store.sending {
                    Text("The rule changed on your Mac while you were editing. Close this and open it again to see the new one.")
                } else if !store.allowsControl {
                    Text("Reconnect to your Mac to save.")
                }
            }
            .listRowBackground(Color.raised).listRowSeparator(.hidden)
        }
    }

    private var selectedTime: StopPolicy.Timing {
        absoluteTime ? .endTime(endTime) : .duration(minutes: duration)
    }
    private func updateTime() {
        if policy.timing != nil { policy.timing = selectedTime }
    }
}

private struct ConditionLabel: View {
    let title: String
    let symbol: String
    let tint: Color
    init(_ title: String, symbol: String, tint: Color) { self.title = title; self.symbol = symbol; self.tint = tint }
    var body: some View {
        Label { Text(title).fontWeight(.medium) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
    }
}

private struct DurationChoices: View {
    @Binding var minutes: Int
    let limit: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach([30, 60, 120, 240, 480].filter { $0 <= limit }, id: \.self) { choice in
                let chosen = choice == minutes
                Button(choice < 60 ? "\(choice)m" : "\(choice / 60)h") { minutes = choice }
                    .font(.subheadline.weight(.semibold)).buttonStyle(.plain)
                    .foregroundStyle(chosen ? Color.ground : Color.ink)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(chosen ? Color.ink : Color.fine, in: .capsule)
                    .accessibilityLabel(Copy.minutes(choice)).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        HStack {
            Text("Minutes")
            Spacer()
            TextField("Minutes", value: $minutes, format: .number.grouping(.never))
                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
    }
}

private struct LimitSection: View {
    let agent: AgentName
    @Binding var limit: StopPolicy.Threshold?

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { limit != nil }, set: { limit = $0 ? .init(remaining: 30, window: 10_080) : nil })) {
                ConditionLabel("\(agent.rawValue) runs low", symbol: "gauge.with.dots.needle.33percent", tint: agent.tint)
            }
            if let current = limit {
                Picker("Limit", selection: Binding(get: { current.window }, set: { limit?.window = $0 })) {
                    Text("This week").tag(10_080)
                    Text("5-hour limit").tag(300)
                }
                .pickerStyle(.segmented)
                HStack(spacing: 14) {
                    Slider(value: Binding(get: { Double(current.remaining) }, set: { limit?.remaining = Int($0.rounded()) }),
                           in: 0...99) { Text("\(agent.rawValue) left") }
                        .tint(agent.tint)
                    Text("\(current.remaining)% left").font(.body.weight(.semibold)).monospacedDigit()
                        .frame(minWidth: 82, alignment: .trailing)
                }
            }
        } footer: {
            if limit != nil {
                Text(agent == .codex ? "Needs a Codex reading from the last 15 minutes."
                    : "Needs a Claude Code status line reading from the last 15 minutes.")
            }
        }
        .listRowBackground(Color.raised).listRowSeparator(.hidden)
    }
}
