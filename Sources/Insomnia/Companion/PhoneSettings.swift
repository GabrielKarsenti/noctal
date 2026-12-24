import Foundation

/// Shows the paired phone every setting in Noctal and makes the changes it
/// asks for, the same way the Settings window does.
@MainActor
struct PhoneSettings {
    /// What Noctal for iPhone shares. `MacLink` owns these two.
    struct Sharing: Equatable {
        var titles: Bool
        var away: Bool
    }
    /// The parts that reach outside Noctal, replaced in tests.
    struct Tools {
        var openAtLogin: @MainActor (Bool) throws -> Void = LoginItem.set
        var savePassword: @Sendable (_ network: String, _ password: String) throws -> Void = {
            try KeychainStore().set(service: KeychainStore.service, account: $0, value: $1)
        }
        var name: @MainActor (String) -> String = RunningApps.displayName
        /// The built-in lists name apps this Mac may not have.
        var installed: @MainActor (String) -> Bool = RunningApps.isInstalled
        var running: @MainActor () -> [RunningApps.Entry] = { RunningApps.candidates(excluding: []) }
        var freezable: @MainActor (Config) -> [String] = { config in
            FreezePlanner.automaticCandidates(config: config, apps: Freezer.runningApps(),
                                              selfBundleId: Bundle.main.bundleIdentifier ?? Paths.bundleIdentifier).map(\.name)
        }
        /// How long to wait for the Keychain, which can stop to ask the person at the Mac.
        var patience = Duration.seconds(3)
    }

    let manager: SessionManager
    let sharing: @MainActor () -> Sharing
    let share: @MainActor (Sharing) -> Void
    var tools = Tools()

    func answer(_ request: SettingsRequest) async -> SettingsReply {
        var problem: String?
        if let edit = request.edit {
            problem = await save(edit)
            Log.info("iPhone settings \(problem == nil ? "saved" : "not saved: \(problem!)")")
        }
        let config = manager.config, now = settings()
        return SettingsReply(settings: now,
                             listed: Set(now.freezeList + now.agentList).filter(tools.installed).sorted().map { .init(id: $0, name: tools.name($0)) },
                             running: tools.running().map { .init(id: $0.bundleID, name: $0.name) },
                             wouldFreeze: tools.freezable(config), longest: Int(config.maxDuration), problem: problem)
    }

    private func settings() -> MacSettings {
        let c = manager.config, sharing = sharing()
        return MacSettings(keepDisplayAwake: c.keepDisplayAwake, presets: c.presets.map { Int($0) }, defaultPreset: Int(c.defaultPreset),
                           darkenDisplay: c.darkenDisplayOnLidClose, lowPowerLidClosed: c.lowPowerOnLidClose, mute: c.muteOnLidClose,
                           pauseDocker: c.dockerRule, freezeOthers: c.freezeAllApps, freezeList: c.freezeList, agentList: c.agentList,
                           lowPowerFloor: c.lowPowerFloor, endFloor: c.endFloor, thermalRules: c.thermalRules,
                           hotspotName: c.hotspotSSID, nudgeSeconds: Int(c.nudgeThreshold), tmuxTargets: c.tmuxTargets,
                           launchAtLogin: c.launchAtLogin, includeTitles: sharing.titles, reachAway: sharing.away)
    }

    /// Returns why nothing, or not everything, was saved.
    private func save(_ edit: SettingsRequest.Edit) async -> String? {
        func wanted() -> (now: MacSettings, new: MacSettings) {
            let now = settings()
            var new = now
            new.apply(from: edit.old, to: edit.new)
            new.hotspotName = new.hotspotName.trimmingCharacters(in: .whitespacesAndNewlines)
            return (now, new)
        }
        let longest = Int(manager.config.maxDuration)
        if let password = edit.hotspotPassword {
            let (now, new) = wanted()
            if let problem = new.problem(replacing: now, longest: longest) { return problem }
            guard !new.hotspotName.isEmpty, (1...63).contains(password.utf8.count) else { return "Enter the hotspot’s name and its password." }
            // The password goes first, so a new name is never left without one.
            if let problem = await store(password, for: new.hotspotName) { return problem }
            manager.services?.locationPermission.requestWhenInUse()
        }

        // Read again: nothing below waits, so nothing can change in between.
        var (now, new) = wanted()
        if let problem = new.problem(replacing: now, longest: longest) { return problem }
        var problem: String?
        if new.launchAtLogin != now.launchAtLogin {
            do { try tools.openAtLogin(new.launchAtLogin) } catch {
                // Keep only what macOS actually applied.
                new.launchAtLogin = now.launchAtLogin
                problem = "Your Mac couldn’t change its login item: \(error.localizedDescription)"
            }
        }
        var config = manager.config
        config.presets = new.presets.map(TimeInterval.init)
        config.defaultPreset = TimeInterval(new.defaultPreset)
        config.darkenDisplayOnLidClose = new.darkenDisplay
        config.lowPowerOnLidClose = new.lowPowerLidClosed
        config.muteOnLidClose = new.mute
        config.dockerRule = new.pauseDocker
        config.freezeAllApps = new.freezeOthers
        config.freezeList = new.freezeList
        config.agentList = new.agentList
        config.lowPowerFloor = new.lowPowerFloor
        config.endFloor = new.endFloor
        config.thermalRules = new.thermalRules
        config.hotspotSSID = new.hotspotName
        config.nudgeThreshold = TimeInterval(new.nudgeSeconds)
        config.tmuxTargets = new.tmuxTargets
        config.launchAtLogin = new.launchAtLogin
        do {
            if config != manager.config {
                try manager.store.saveConfig(config)
                manager.config = config
            }
        } catch { return "Your Mac couldn’t save its settings: \(error.localizedDescription)" }
        if new.keepDisplayAwake != now.keepDisplayAwake {
            manager.setKeepDisplayAwake(new.keepDisplayAwake)
            problem = problem ?? manager.lastError
        }
        // A floor input: apply it now if the lid is already closed.
        if new.lowPowerLidClosed != now.lowPowerLidClosed { manager.services?.reevaluateFloors() }
        share(Sharing(titles: new.includeTitles, away: new.reachAway))
        return problem
    }

    private func store(_ password: String, for network: String) async -> String? {
        let save = tools.savePassword, patience = tools.patience
        let (results, report) = AsyncStream.makeStream(of: String?.self)
        Task.detached {
            do {
                try save(network, password)
                report.yield(nil)
            } catch { report.yield("Your Mac couldn’t save the password: \(error.localizedDescription)") }
        }
        let limit = Task {
            try? await Task.sleep(for: patience)
            report.yield("Your Mac is asking for permission to save the password. Answer it there, then save again.")
        }
        defer { limit.cancel() }
        for await result in results { return result }
        return nil
    }
}
