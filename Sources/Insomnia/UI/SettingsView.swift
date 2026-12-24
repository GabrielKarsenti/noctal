import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The settings window. Every change is written straight through
/// `manager.config` to config.json.
struct SettingsView: View {
    let manager: SessionManager

    @State private var newLength = ""
    @State private var lengthError: String?
    @State private var newPane = ""
    @State private var hotspotSetup = false
    @State private var loginItemError: String?

    var body: some View {
        Form {
            generalSection
            lidSection
            powerSection
            hotspotSection
            advancedSection
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 480, idealHeight: 640)
        .sheet(isPresented: $hotspotSetup) { HotspotSetupView(manager: manager) }
    }

    // MARK: Saving

    private func bind<T: Equatable>(_ keyPath: WritableKeyPath<Config, T>) -> Binding<T> {
        Binding(get: { manager.config[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }

    private func update(_ change: (inout Config) -> Void) {
        var c = manager.config
        change(&c)
        guard c != manager.config else { return }
        manager.config = c
        do { try manager.store.saveConfig(c) } catch { Log.error("could not save config: \(error.localizedDescription)") }
    }

    // MARK: Sections

    private var generalSection: some View {
        Section {
            Toggle("Open Noctal when you log in", isOn: launchAtLogin)
            if let loginItemError { Text(loginItemError).font(.caption).foregroundStyle(.red) }
            Toggle("Keep the screen on too", isOn: Binding(
                get: { manager.config.keepDisplayAwake }, set: { manager.setKeepDisplayAwake($0) }))
        } header: { Text("General") } footer: {
            Text("To choose when Noctal turns off, click the sun or moon in the menu bar.")
        }
    }

    private var lidSection: some View {
        Section {
            Toggle("Turn off the screen and keyboard light", isOn: bind(\.darkenDisplayOnLidClose))
            Toggle("Mute the sound", isOn: bind(\.muteOnLidClose))
            Toggle("Save battery with Low Power Mode", isOn: bind(\.lowPowerOnLidClose))
                // Apply it now if the lid is already closed.
                .onChange(of: manager.config.lowPowerOnLidClose) { manager.services?.reevaluateFloors() }
            Toggle("Pause other apps", isOn: bind(\.freezeAllApps))
            appList("Always pause", list: \.freezeList, other: \.agentList)
            appList("Never pause", list: \.agentList, other: \.freezeList)
        } header: { Text("While the lid is closed") } footer: {
            Text("Paused apps carry on when you open the lid. Claude, Codex, code editors, terminals and Apple’s own apps keep running unless you add them to Always pause.")
        }
    }

    private var powerSection: some View {
        Section {
            Stepper(value: bind(\.lowPowerFloor), in: 0...100, step: 5) {
                LabeledContent("Use Low Power Mode below", value: "\(manager.config.lowPowerFloor)%")
            }
            Stepper(value: bind(\.endFloor), in: 0...100, step: 5) {
                LabeledContent("Turn Noctal off below", value: "\(manager.config.endFloor)%")
            }
            Toggle("Protect your Mac from heat", isOn: bind(\.thermalRules))
        } header: { Text("Battery and heat") } footer: {
            Text("Heat protection uses Low Power Mode when your Mac is hot and turns Noctal off if it gets too hot.")
        }
    }

    private var hotspotSection: some View {
        Section {
            LabeledContent("Join your iPhone hotspot") {
                Button(manager.config.hotspotSSID.isEmpty ? "Set up…" : "\(manager.config.hotspotSSID)…") { hotspotSetup = true }
            }
        } header: { Text("If Wi-Fi drops") }
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Timer lengths") {
                ForEach(manager.config.presets, id: \.self) { length in
                    HStack {
                        Text(StopPolicy.words(minutes: Int(length / 60)))
                        Spacer()
                        removeButton { update { $0.presets.removeAll { $0 == length } } }
                    }
                }
                HStack {
                    TextField("New length", text: $newLength, prompt: Text("45m, 2h or 1d")).onSubmit(addLength)
                    Button("Add", action: addLength).disabled(DurationParser.seconds(from: newLength) == nil)
                }
                if let lengthError { Text(lengthError).font(.caption).foregroundStyle(.red) }
            }
            DisclosureGroup("Continue tmux after an outage") {
                Text("After your Mac has been offline a while, Noctal types “continue” in these tmux panes.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(manager.config.tmuxTargets, id: \.self) { pane in
                    HStack {
                        Text(pane).monospaced()
                        Spacer()
                        removeButton { update { $0.tmuxTargets.removeAll { $0 == pane } } }
                    }
                }
                HStack {
                    TextField("New pane", text: $newPane, prompt: Text("work:1.0")).onSubmit(addPane)
                    Button("Add", action: addPane).disabled(newPane.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Stepper(value: Binding(get: { Int(manager.config.nudgeThreshold) },
                                       set: { seconds in update { $0.nudgeThreshold = TimeInterval(seconds) } }), in: 10...900, step: 10) {
                    LabeledContent("After", value: "\(Int(manager.config.nudgeThreshold)) seconds offline")
                }
            }
        } header: { Text("Advanced") }
    }

    private func addLength() {
        guard let seconds = DurationParser.seconds(from: newLength) else { return }
        guard seconds <= manager.config.maxDuration else {
            lengthError = "Timers can be up to \(StopPolicy.words(minutes: Int(manager.config.maxDuration / 60)))."
            return
        }
        lengthError = nil
        update { $0.presets = Array(Set($0.presets + [seconds])).sorted() }
        newLength = ""
    }

    private func addPane() {
        let pane = newPane.trimmingCharacters(in: .whitespaces)
        guard !pane.isEmpty else { return }
        update { if !$0.tmuxTargets.contains(pane) { $0.tmuxTargets.append(pane) } }
        newPane = ""
    }

    private var launchAtLogin: Binding<Bool> {
        Binding(
            get: { manager.config.launchAtLogin },
            set: { on in
                do {
                    try LoginItem.set(on)
                    loginItemError = nil
                    // Persist only what macOS actually applied.
                    update { $0.launchAtLogin = on }
                } catch {
                    loginItemError = "Login item: \(error.localizedDescription)"
                    Log.error("launch at login \(on ? "register" : "unregister") failed: \(error.localizedDescription)")
                }
            }
        )
    }

    // MARK: Apps

    /// Shows only apps on this Mac. The built-in lists name many more, which stay saved.
    private func appList(_ title: String, list: WritableKeyPath<Config, [String]>, other: WritableKeyPath<Config, [String]>) -> some View {
        let shown = manager.config[keyPath: list].filter(RunningApps.isInstalled)
        func add(_ id: String) {
            update {
                // An app can't sensibly be on both lists.
                $0[keyPath: other].removeAll { $0 == id }
                if !$0[keyPath: list].contains(id) { $0[keyPath: list].append(id) }
            }
        }
        return DisclosureGroup {
            ForEach(shown, id: \.self) { id in
                HStack {
                    Text(RunningApps.displayName(for: id))
                    Spacer()
                    removeButton { update { $0[keyPath: list].removeAll { $0 == id } } }
                }
            }
            Menu("Add an app") {
                ForEach(RunningApps.candidates(excluding: manager.config[keyPath: list]), id: \.bundleID) { app in
                    Button(app.name) { add(app.bundleID) }
                }
                Divider()
                Button("Choose from Applications…") { if let id = RunningApps.choose() { add(id) } }
            }
            .fixedSize()
        } label: {
            LabeledContent(title, value: shown.isEmpty ? "None" : shown.count == 1 ? "1 app" : "\(shown.count) apps")
        }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
            .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove")
    }
}

/// macOS opening Noctal at login.
enum LoginItem {
    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

/// Running apps offered by "Add running app…": everything with a bundle id
/// that is not Apple's own.
@MainActor
enum RunningApps {
    struct Entry: Hashable {
        let bundleID: String
        let name: String
    }

    static func candidates(excluding: [String]) -> [Entry] {
        let me = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var out: [Entry] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple."), id != me,
                  app.activationPolicy != .prohibited,
                  !excluding.contains(id), !seen.contains(id) else { continue }
            seen.insert(id)
            out.append(Entry(bundleID: id, name: app.localizedName ?? id))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func isInstalled(_ bundleID: String) -> Bool {
        !bundleID.hasSuffix(".helper") && NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    /// Asks for an app that may not be open.
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    /// Name of a running app for a bundle id, or the last path component.
    static func displayName(for bundleID: String) -> String {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
           let name = app.localizedName {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }
}
