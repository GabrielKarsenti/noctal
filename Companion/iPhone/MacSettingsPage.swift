import SwiftUI

/// The Settings tab: everything Noctal can be told to do on the Mac.
struct MacSettingsPage: View {
    let store: PhoneStore
    let rule: MacRule

    var body: some View {
        NavigationStack {
            Clocked(store: store) { now in SettingsForm(store: store, rule: rule, now: now) }
                .navigationTitle("Settings")
        }
        .tint(Color.codexBlue)
        .environment(\.colorScheme, rule.keepsAwake ? .light : .dark)
        .preferredColorScheme(rule.keepsAwake ? .light : .dark)
    }
}

private struct SettingsForm: View {
    @Bindable var store: PhoneStore
    let rule: MacRule
    let now: Date

    var body: some View {
        let live = store.isSample || store.isLive(at: now)
        Form {
            SettingsStatus(live: live, offered: store.offersSettings, asleep: store.asleepSince != nil,
                           read: store.macReply != nil, note: store.settingsNote ?? store.controlProblem)
            KeepAwakeSection(store: store, rule: rule, now: now, live: live)
            if store.macReply != nil {
                Group {
                    LidSection(store: store)
                    PowerSection(settings: $store.macSettings)
                    NetworkSection(store: store)
                    AppSection(settings: $store.macSettings, overRelay: store.source == .relay)
                }
                .disabled(!live)
            }
            Section {
                Button { store.presenting = .settings } label: { Text("Connection").foregroundStyle(Color.ink) }
            }
            .settingsRows()
        }
        .settingsForm()
        .refreshable { await store.refresh(); await store.readSettings() }
        // Picks up changes made on the Mac while this is open.
        .task(id: live) {
            while live && !Task.isCancelled {
                await store.readSettings()
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
    }
}

private extension View {
    func settingsForm() -> some View {
        scrollContentBackground(.hidden).background(Color.ground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
    }
    func settingsRows() -> some View { listRowBackground(Color.raised) }
}

private struct SettingsStatus: View {
    let live: Bool
    let offered: Bool
    let asleep: Bool
    let read: Bool
    let note: String?

    var body: some View {
        if let text {
            Section {
                HStack(spacing: 12) {
                    if live && offered && !read { ProgressView() }
                    Text(text)
                }
            }
            .settingsRows()
        }
    }
    private var text: String? {
        if asleep { return "Your Mac is asleep. Wake it to change its settings." }
        if !live { return "Reconnect to your Mac to change its settings." }
        if !offered { return "Update Noctal on your Mac to change its settings from here." }
        return read ? note : "Reading your Mac’s settings…"
    }
}

private struct KeepAwakeSection: View {
    @Bindable var store: PhoneStore
    let rule: MacRule
    let now: Date
    let live: Bool
    @State private var confirmingSleep = false

    var body: some View {
        Section {
            Toggle("Keep your Mac awake", isOn: Binding(get: { rule.keepsAwake }, set: {
                store.send($0 ? .turnOn : .turnOff, expecting: rule)
            }))
            .disabled(!store.allowsControl || store.sending)
            Button { store.presenting = .sleep } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stop when").foregroundStyle(Color.ink)
                    Caption(Copy.conditions(rule, now: now).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "You turn it off yourself")
                }
            }
            if store.macReply != nil {
                Group {
                    Toggle("Keep the screen on too", isOn: $store.macSettings.keepDisplayAwake)
                    NavigationLink {
                        TimersPage(store: store)
                    } label: {
                        Text("Timer lengths")
                    }
                }
                .disabled(!live)
            }
            if store.offersSettings {
                Button("Put your Mac to sleep") { confirmingSleep = true }
                    .disabled(!store.allowsControl || store.sending)
                    .sleepConfirmation($confirmingSleep, store: store, rule: rule)
            }
        } header: { Text("Keep awake") }
        .settingsRows()
    }
}

private struct LidSection: View {
    @Bindable var store: PhoneStore

    var body: some View {
        Section {
            Toggle("Turn off the screen and keyboard light", isOn: $store.macSettings.darkenDisplay)
            Toggle("Mute the sound", isOn: $store.macSettings.mute)
            Toggle("Save battery with Low Power Mode", isOn: $store.macSettings.lowPowerLidClosed)
            Toggle("Pause other apps", isOn: $store.macSettings.freezeOthers)
            NavigationLink("Always pause") {
                AppListPage(title: "Always pause", about: "These pause while the lid is closed and carry on when it opens.",
                            store: store, list: \.freezeList, other: \.agentList)
            }
            NavigationLink("Never pause") {
                AppListPage(title: "Never pause", about: "These keep running while the lid is closed.",
                            store: store, list: \.agentList, other: \.freezeList)
            }
        } header: { Text("While the lid is closed") } footer: {
            Text("Claude, Codex, code editors, terminals and Apple’s own apps keep running unless you add them to Always pause.")
        }
        .settingsRows()
    }
}

private struct PowerSection: View {
    @Binding var settings: MacSettings

    var body: some View {
        Section {
            Stepper(value: $settings.lowPowerFloor, in: 0...100, step: 5) {
                FloorLabel(title: "Use Low Power Mode", floor: settings.lowPowerFloor)
            }
            Stepper(value: $settings.endFloor, in: 0...100, step: 5) {
                FloorLabel(title: "Turn Noctal off", floor: settings.endFloor)
            }
            Toggle("Protect your Mac from heat", isOn: $settings.thermalRules)
        } header: { Text("Battery and heat") } footer: {
            Text("Heat protection uses Low Power Mode when your Mac is hot and turns Noctal off if it gets too hot.")
        }
        .settingsRows()
    }
}

private struct FloorLabel: View {
    let title: String
    let floor: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Caption(floor == 0 ? "Never for low battery" : "Below \(floor)% battery").monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct NetworkSection: View {
    let store: PhoneStore

    var body: some View {
        let settings = store.macSettings
        Section {
            NavigationLink { HotspotPage(store: store) } label: {
                LabeledContent("Join your iPhone hotspot", value: settings.hotspotName.isEmpty ? "Off" : settings.hotspotName)
            }
        } header: { Text("If Wi-Fi drops") }
        .settingsRows()
    }
}

private struct AppSection: View {
    @Binding var settings: MacSettings
    let overRelay: Bool
    @State private var confirming = false

    var body: some View {
        Section {
            Toggle("Open Noctal when you log in", isOn: $settings.launchAtLogin)
            Toggle("Show chat titles on this iPhone", isOn: $settings.includeTitles)
            Toggle("Reach your Mac from anywhere", isOn: Binding(get: { settings.reachAway }, set: { on in
                // Turning it off from away would cut this phone off.
                if on || !overRelay { settings.reachAway = on } else { confirming = true }
            }))
            .confirmationDialog("Stop reaching your Mac from anywhere?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Turn off", role: .destructive) { settings.reachAway = false }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You’re connected over the internet now, so this iPhone loses your Mac until they’re on the same Wi-Fi or close together.")
            }
        } header: { Text("Noctal on your Mac") }
        .settingsRows()
    }
}

// MARK: Lists

// These read the store themselves, so they stay current while they're open.
private struct TimersPage: View {
    @Bindable var store: PhoneStore
    @State private var amount = 45
    @State private var unit = 60

    var body: some View {
        let settings = store.macSettings, longest = store.macReply?.longest ?? 0
        let seconds = amount.multipliedReportingOverflow(by: unit).partialValue
        let fits = amount > 0 && amount <= longest / unit
        Form {
            Section {
                ForEach(settings.presets, id: \.self) { length in Text(Copy.minutes(length / 60)) }
                    .onDelete { store.macSettings.presets.remove(atOffsets: $0) }
            } footer: { Text("You can pick these when you set Noctal to turn off after a while. Swipe one to delete it.") }
            .settingsRows()
            Section {
                HStack {
                    TextField("Length", value: $amount, format: .number.grouping(.never)).keyboardType(.numberPad)
                    Picker("Unit", selection: $unit) {
                        Text("minutes").tag(60)
                        Text("hours").tag(3_600)
                        Text("days").tag(86_400)
                    }
                    .labelsHidden()
                }
                Button("Add timer") {
                    store.macSettings.presets = (settings.presets + [seconds]).sorted()
                }
                .disabled(!fits || settings.presets.contains(seconds))
            } footer: {
                if !fits { Text("Choose a length up to \(Copy.minutes(longest / 60)).") }
            }
            .settingsRows()
        }
        .disabled(!store.takesSettings)
        .settingsForm().navigationTitle("Timer lengths")
    }
}

private struct AppListPage: View {
    let title: String
    let about: String
    let store: PhoneStore
    let list: WritableKeyPath<MacSettings, [String]>
    /// An app can't sensibly be on both lists, so those aren't offered.
    let other: WritableKeyPath<MacSettings, [String]>

    var body: some View {
        let settings = store.macSettings, saved = settings[keyPath: list], running = store.macReply?.running ?? []
        let names = Dictionary((running + (store.macReply?.listed ?? [])).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        // The Mac's built-in lists also name apps it doesn't have.
        let listed = saved.filter { names[$0] != nil }
        let open = running.filter { !saved.contains($0.id) && !settings[keyPath: other].contains($0.id) }
        Form {
            Section {
                ForEach(listed, id: \.self) { app in Text(names[app] ?? app) }
                    .onDelete { gone in
                        let ids = gone.map { listed[$0] }
                        store.macSettings[keyPath: list].removeAll { ids.contains($0) }
                    }
                if listed.isEmpty { Text("None yet").foregroundStyle(Color.mist) }
            } footer: { Text(about + (listed.isEmpty ? "" : " Swipe an app to remove it.")) }
            .settingsRows()
            if !open.isEmpty {
                Section {
                    ForEach(open) { app in
                        Button { store.macSettings[keyPath: list].append(app.id) } label: {
                            HStack {
                                Text(app.name)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.codexBlue)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Add \(app.name)")
                    }
                } header: { Text("Add an app that’s open on your Mac") }
                .settingsRows()
            }
        }
        .disabled(!store.takesSettings)
        .settingsForm().navigationTitle(title)
    }
}

private struct HotspotPage: View {
    let store: PhoneStore
    @State private var name: String
    @State private var password = ""

    init(store: PhoneStore) {
        self.store = store
        _name = State(initialValue: store.macSettings.hotspotName)
    }

    var body: some View {
        let saved = store.macSettings.hotspotName
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Every network has its own password, so a new name needs one.
        let ready = typed.isEmpty ? !saved.isEmpty : !password.isEmpty
        Form {
            Section {
                TextField("Hotspot name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password)
                Button("Save") {
                    store.saveHotspot(typed, password: typed.isEmpty ? "" : password)
                    password = ""
                }
                .disabled(!ready || store.savingSettings)
            } footer: {
                Text("Your Mac joins this hotspot when Wi-Fi drops. The password goes into its Keychain and is never sent back here. Clear the name to stop using a hotspot.")
            }
            .settingsRows()
            if let note = store.settingsNote { Section { Text(note) }.settingsRows() }
        }
        .disabled(!store.takesSettings)
        .settingsForm().navigationTitle("Hotspot")
    }
}
