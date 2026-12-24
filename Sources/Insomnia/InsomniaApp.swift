import AppKit
import ServiceManagement
import SwiftUI

/// Menu bar app. The status item is an `NSStatusItem` hosting SwiftUI, and
/// the settings window is an `NSWindow` this app opens itself (see
/// `SettingsWindow`), so there is no SwiftUI scene with any content in it.
/// `App` still requires one, hence the empty `Settings`.
@main
struct InsomniaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let manager: SessionManager
    let status: any StatusSource
    let secrets: any HotspotSecretStore
    let locationPermission: LocationPermission
    private var statusItem: StatusItemController?
    private var settingsWindow: SettingsWindow?
    private var terminating = false

    override init() {
        let manager = SessionManager.live()
        self.manager = manager
        secrets = KeychainHotspotSecretStore(keychain: KeychainStore()) {
            manager.config.hotspotSSID
        }
        if let services = manager.services {
            status = LiveStatusSource(services: services)
            locationPermission = services.locationPermission
        } else {
            Log.error("live SessionManager has no AppServices; using placeholder status")
            status = PlaceholderStatus()
            locationPermission = LocationPermission()
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon even when run from `swift run` (the bundle has LSUIElement).
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        // Only the Chats window, so it can be tried beside the installed app
        // without a second copy touching sleep, power or the iPhone link.
        if CommandLine.arguments.contains("--chats-only") {
            NSApp.setActivationPolicy(.regular)
            ChatsWindow.shared.show()
            func value(_ name: String) -> String? {
                CommandLine.arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
            }
            if let text = value("search") { ChatsWindow.shared.store.query = text }
            if let id = value("chat") { ChatsWindow.shared.store.selection = .chat(id) }
            return
        }
        #endif
        Log.info("launched")
        // Run once when moving the signed app to its new URL. Respect a disabled login item.
        if CommandLine.arguments.contains("--migrate-login"), manager.config.launchAtLogin {
            let login = SMAppService.mainApp
            do {
                if login.status == .enabled { try login.unregister() }
                if login.status == .notRegistered || login.status == .notFound {
                    try login.register()
                }
                Log.info("Noctal login item enabled: " + String(login.status == .enabled))
            } catch { Log.error("Noctal login migration: " + error.localizedDescription) }
        }
        let settings = SettingsWindow { [manager] in AnyView(SettingsView(manager: manager)) }
        settingsWindow = settings
        statusItem = StatusItemController(manager: manager, status: status) { [weak settings] in
            settings?.show()
        }
        UsageDashboard.shared.attach(manager) { [weak self] in self?.statusItem?.toggleDropdown() }
        if CommandLine.arguments.contains("--chats") { ChatsWindow.shared.show() }
        Task {
            await manager.reconcile()
            let linking = Task { await MacLink.shared.connect(to: manager) }
            if CommandLine.arguments.contains("--pair-iphone") {
                await linking.value
                let link = MacLink.shared
                link.show()
                if link.pair == nil {
                    link.includeTitles(false)
                    link.enable()
                } else {
                    link.reveal(true)
                }
                Log.info(link.showCode ? "iPhone pairing code displayed" : "iPhone pairing unavailable")
            }
            if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--codex-left=") }),
               let limit = Int(arg.dropFirst("--codex-left=".count)) {
                let both = CommandLine.arguments.contains("--or-agents-idle")
                if (0...99).contains(limit) {
                    UserDefaults.standard.set(limit, forKey: "weeklyCodexRemaining")
                    UserDefaults.standard.set(both, forKey: "sleepEarlyWhenBothIdle")
                }
                await manager.sleepAtCodexRemaining(limit, orAgentsIdle: both)
                if (0...99).contains(limit) && manager.session?.codexLimit == 100 - limit && both && manager.session?.waitsForAgents == true {
                    Log.info("Sleep rule armed: \(limit)% weekly Codex remaining OR Codex and Claude idle for 30 seconds")
                }
                await manager.pollCodexUsage()
            } else if CommandLine.arguments.contains("--keep-awake-until-agents-finish") {
                await manager.keepAwakeUntilAgentsFinish()
            } else if CommandLine.arguments.contains("--keep-awake-indefinitely") {
                await manager.keepAwakeIndefinitely()
            }
        }
    }

    /// Quitting always ends the session (spec 1). Terminate is deferred until
    /// the end has run. A second quit while that is pending is refused rather
    /// than allowed through: `.terminateNow` there would exit mid-cleanup.
    /// If the end could not run (recovery lock busy, journal unreadable),
    /// left the journal dirty with no agent to retry, or could not remove
    /// session.json, the app stays so its own retry can finish the job;
    /// quitting then would abandon a live session.
    func applicationWillTerminate(_ notification: Notification) {
        UsageDashboard.shared.shutdown()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        UsageDashboard.shared.showDashboard()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateCancel }
        terminating = true
        Task {
            let outcome = await manager.end(reason: .quit)
            switch outcome {
            case .restored, .incomplete(agentArmed: true):
                sender.reply(toApplicationShouldTerminate: true)
            case .locked, .incomplete(agentArmed: false), .sessionRetained, .journalUnreadable:
                Log.error("quit deferred: recovery still pending (\(outcome)); staying to retry")
                terminating = false
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
