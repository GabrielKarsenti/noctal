import AppKit
import Foundation
import Network
import Observation
import SwiftUI

@Observable @MainActor
final class MacLink {
    static let shared = MacLink()
    @ObservationIgnored private let monitor = MacMonitor.shared
    @ObservationIgnored private let listener = FeedListener()
    @ObservationIgnored private weak var manager: SessionManager?
    @ObservationIgnored private var refreshLoop: Task<Void,Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var lastExport: Date?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private let storage = UserDefaults.standard
    private(set) var pair: PhonePair?
    private(set) var summary: MonitorSnapshot?
    private(set) var network = "Off"
    private(set) var folder: URL?
    private(set) var folderText = ""
    private(set) var titles = true
    private(set) var problem: String?
    private(set) var showCode = false
    private(set) var copied = false
    private(set) var phones: [TrustedPhone] = []
    private(set) var handingTo: TrustedPhone?
    private(set) var handoffNote: String?
    /// Reachable through the relay when the phone is on another network.
    private(set) var away = true
    private(set) var awayText = ""
    @ObservationIgnored private let usage = LiveUsage()
    @ObservationIgnored private let chats = PhoneChats()
    @ObservationIgnored private var relay: RelayClient?
    @ObservationIgnored private var relayUpkeep: Task<Void,Never>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let paths = NWPathMonitor()
    @ObservationIgnored private var lastPath: String?
    @ObservationIgnored private var clipboardOwner: Int?
    @ObservationIgnored private var eraseTask: Task<Void,Never>?
    func connect(to manager: SessionManager) async {
        self.manager = manager
        titles = storage.object(forKey: "phone.includeTitles") as? Bool ?? true
        folder = storage.url(forKey: "phone.updateDirectory")
        away = storage.object(forKey: "phone.away") as? Bool ?? true
        storage.removeObject(forKey: "phone.prompts") // From when the phone could send prompts.
        watchNetwork()
        guard storage.bool(forKey: "phone.enabled") else { return }
        do {
            // After an update macOS can hold this until someone answers a Keychain
            // prompt. The rest of Noctal, and keeping awake, must not wait for that.
            let saved = try await Task.detached(priority: .userInitiated) { try PairStore.load() }.value
            guard pair == nil, storage.bool(forKey: "phone.enabled") else { return }
            guard let saved else { throw LinkError.storage }
            try resume(saved)
        } catch { problem = error.localizedDescription }
    }
    private func resume(_ value: PhonePair) throws {
        stopTasks()
        pair = value
        network = "Starting…"
        listener.report = { [weak self] status in
            guard let self else { return }
            if status != self.network { Log.info("iPhone link: \(status)") }
            self.network = status
            if status.hasPrefix("Connected") { self.showCode = false }
        }
        listener.currentSnapshot = { [weak self] in self?.currentSnapshot() }
        listener.handle = { [weak self] request in
            guard let self, let manager = self.manager, !self.handling,
                  self.pair?.identifier == value.identifier else { throw LinkError.unavailable }
            self.handling = true
            defer { self.handling = false }
            let token = self.generation
            var rejection: MonitorSnapshot.ControlRejection?
            do {
                try await PhoneControls(manager: manager, defaults: self.storage).apply(request)
            } catch {
                guard request.extended else { throw error }
                rejection = error as? MonitorSnapshot.ControlRejection ?? .failed
            }
            var updated = await self.monitor.read(rule: self.rule(), includeTitles: self.titles)
            guard token == self.generation else { throw LinkError.expired }
            if updated.rule != self.rule() { updated.idle = nil }
            updated.rule = self.rule()
            self.summary = updated
            self.listener.snapshot = updated
            // Answer now with what this Mac knows. The phone asks again
            // for the new numbers, which take a few seconds.
            if request.action == .refresh { self.usage.refresh() }
            if request.action == .sleep, rejection == nil {
                // Late enough for the answer to reach the phone first.
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await manager.sleepIfOff()
                }
            }
            updated = self.dressed(updated)
            updated.rejection = rejection
            Log.info("iPhone request \(rejection == nil ? "confirmed" : "rejected"): \(request.action)")
            return updated
        }
        listener.handleChat = { [weak self] request in
            guard let self, self.pair?.identifier == value.identifier else { return ChatReply(problem: "Your Mac stopped sharing.") }
            let id = await self.monitor.chatID(for: request.chat)
            return self.chats.answer(request, id: id)
        }
        listener.handleSettings = { [weak self] request in
            guard let self, let manager = self.manager else { return nil }
            let settings = PhoneSettings(manager: manager, sharing: { .init(titles: self.titles, away: self.away) }, share: { new in
                guard self.pair?.identifier == value.identifier else { return }
                if new.titles != self.titles { self.includeTitles(new.titles) }
                if new.away != self.away { self.reachAway(new.away, after: .seconds(2)) }
            })
            let reply = await settings.answer(request)
            return self.pair?.identifier == value.identifier ? reply : nil
        }
        do { try listener.start(pair: value) }
        catch { network = "Local network unavailable. Try reconnecting." }
        storage.set(true, forKey: "phone.enabled")
        problem = nil
        usage.load()
        schedule()
        startRelay()
    }

    // MARK: Away from this Wi-Fi

    private func startRelay() {
        stopRelay()
        guard away, let pair else { return }
        let client = RelayClient(pair: pair, side: .mac)
        relay = client
        awayText = "Connecting…"
        let status: @Sendable (Bool) -> Void = { [weak self] up in
            Task { @MainActor [weak self] in
                guard let self, self.relay === client else { return }
                self.awayText = up ? "Ready" : "Reconnecting…"
                Log.info("iPhone relay: \(up ? "ready" : "disconnected")")
            }
        }
        let accept: @Sendable (RelayStream) -> Void = { [weak self] stream in
            Task { @MainActor [weak self] in
                guard let self, self.relay === client else { return stream.cancel() }
                self.listener.accept(stream)
            }
        }
        Task { await client.host(status: status, accept: accept) }
        relayUpkeep = Task {
            while !Task.isCancelled {
                await RelayHost.noctal.stayAwake()
                try? await Task.sleep(for: .seconds(3 * 3600))
            }
        }
    }
    private func stopRelay() {
        relayUpkeep?.cancel()
        relayUpkeep = nil
        if let relay { Task { await relay.end() } }
        relay = nil
        awayText = ""
    }
    private func watchNetwork() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.relay?.reconnect() }
        }
        paths.pathUpdateHandler = { [weak self] path in
            let name = path.status == .satisfied ? path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.name).sorted().joined(separator: " ") : ""
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.lastPath = name }
                if let last = self.lastPath, last != name, !name.isEmpty { await self.relay?.reconnect() }
            }
        }
        paths.start(queue: .global(qos: .utility))
    }
    /// `delay` lets the answer to a phone that came through the relay leave first.
    func reachAway(_ enabled: Bool, after delay: Duration = .zero) {
        away = enabled
        storage.set(enabled, forKey: "phone.away")
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard away == enabled else { return }
            if enabled { startRelay() } else { stopRelay() }
        }
    }

    func enable() {
        do {
            let value = try PairStore.load() ?? .random()
            try PairStore.store(value)
            try resume(value)
            showCode = true
        } catch { problem = error.localizedDescription }
    }
    func findPhones() {
        handoffNote = nil
        Task { phones = await PhoneHandoff.reachable() }
    }
    /// Pairs a phone this Mac already trusts, without showing the code.
    func pairPhone(_ phone: TrustedPhone) {
        guard handingTo == nil else { return }
        handoffNote = nil
        do {
            let value = try pair ?? PairStore.load() ?? .random()
            if pair == nil {
                try PairStore.store(value)
                try resume(value)
            }
            handingTo = phone
            Task {
                defer { handingTo = nil }
                do {
                    let opened = try await PhoneHandoff.deliver(value, to: phone)
                    handoffNote = opened ? "Paired. Noctal is open on \(phone.name)."
                        : "Sent. Unlock \(phone.name) and open Noctal to finish."
                    Log.info("iPhone pairing delivered\(opened ? "" : "; phone not opened")")
                } catch { handoffNote = error.localizedDescription }
            }
        } catch { problem = error.localizedDescription }
    }
    func reveal(_ visible: Bool) { showCode = visible && pair != nil }
    // Only write a key after an explicit click. Leave subsequent clipboard contents alone.
    func copyPairingCode() {
        guard showCode, let pair else { return }
        let board = NSPasteboard.general
        clearCopiedCode()
        let value = NSPasteboardItem()
        value.setString(pair.code, forType: .string)
        value.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.clearContents()
        guard board.writeObjects([value]) else { return }
        clipboardOwner = board.changeCount
        copied = true
        eraseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.clearCopiedCode()
        }
    }
    private func clearCopiedCode() {
        eraseTask?.cancel()
        eraseTask = nil
        copied = false
        if let owner = clipboardOwner, NSPasteboard.general.changeCount == owner {
            NSPasteboard.general.clearContents()
        }
        clipboardOwner = nil
    }
    func forget() {
        clearCopiedCode()
        stopTasks()
        storage.set(false, forKey: "phone.enabled")
        pair = nil
        network = "Off"
        excludeFolder()
        showCode = false
        do {
            try PairStore.clear()
            problem = nil
        } catch { problem = "Sharing stopped. Keychain could not forget the code. Unlock the Mac and retry." }
    }
    func tryAgain() {
        guard let pair else { return }
        do { try resume(pair) } catch { problem = error.localizedDescription }
    }
    func includeTitles(_ enabled: Bool) {
        titles = enabled
        storage.set(enabled, forKey: "phone.includeTitles")
        lastExport = nil
        listener.snapshot = nil
        summary = nil
        schedule()
    }
    func chooseFolder() {
        guard let pair else { return }
        let dialog = NSOpenPanel()
        dialog.title = "Choose a private folder accessible in Files"
        dialog.message = "Noctal writes an encrypted Mac.insomnia file here. To check away from home, choose a private folder in iCloud Drive."
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.canCreateDirectories = true
        dialog.allowsMultipleSelection = false
        dialog.prompt = "Use folder"
        let cloud = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: cloud.path) { dialog.directoryURL = cloud }
        guard dialog.runModal() == .OK, let selected = dialog.url else { return }
        do {
            let dir = selected.lastPathComponent == "Insomnia" ? selected : selected.appending(path: "Insomnia")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw LinkError.cannotOpen }
            let dest = dir.appending(path: PhonePair.fileName)
            if FileManager.default.fileExists(atPath: dest.path) {
                // Only overwrite an update belonging to this pairing.
                guard let data = LocalMetrics.smallFile(dest, max: PhonePair.maxSize),
                      (try? pair.open(data)) != nil else {
                    problem = "That folder already contains another update. Choose a new, empty folder."
                    return
                }
            }
            folder = dir
            storage.set(dir, forKey: "phone.updateDirectory")
            lastExport = nil
            folderText = "Saving the first update…"
            problem = nil
            schedule()
        } catch { problem = "Choose a writable, private folder in iCloud Drive." }
    }
    func excludeFolder() {
        folder = nil
        storage.removeObject(forKey: "phone.updateDirectory")
        folderText = ""
        lastExport = nil
        if pair != nil { schedule() }
    }
    private func stopTasks() {
        generation = UUID()
        refreshLoop?.cancel()
        stopRelay()
        listener.stop()
        listener.handle = nil
        listener.handleChat = nil
        listener.handleSettings = nil
        summary = nil
        lastExport = nil
    }

    @ObservationIgnored private var handling = false
    private func rule() -> MacRule {
        guard let manager else { return .init(enabled: false, remaining: nil, requiresIdle: false, leaseEnd: nil) }
        return PhoneControls(manager: manager, defaults: storage).rule
    }
    private func currentSnapshot() -> MonitorSnapshot? {
        guard var snapshot = summary, Date().timeIntervalSince(snapshot.captured) <= 45 else { return nil }
        let currentRule = rule()
        if snapshot.rule.selectedPolicy.idleSeconds != currentRule.selectedPolicy.idleSeconds { snapshot.idle = nil }
        snapshot.rule = currentRule
        let now = Date()
        snapshot.captured = now
        snapshot.codex.windows.removeAll { !$0.isValid(at: now) }
        snapshot.claude.windows.removeAll { !$0.isValid(at: now) }
        return dressed(snapshot)
    }
    /// Adds what only a phone on a live connection needs.
    private func dressed(_ snapshot: MonitorSnapshot) -> MonitorSnapshot {
        var snapshot = snapshot
        usage.apply(to: &snapshot)
        snapshot.offers = .init(summaries: ChatSummarizer.unavailable == nil, settings: true)
        return snapshot
    }

    private func schedule() {
        generation = UUID()
        let token = generation
        refreshLoop?.cancel()
        guard let pair else { return }
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, token == self.generation else { return }
                var value = await self.monitor.read(rule: self.rule(), includeTitles: self.titles)
                guard !Task.isCancelled, token == self.generation else { return }
                if self.handling || (self.summary?.captured ?? .distantPast) > value.captured {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                if value.rule != self.rule() { value.idle = nil }
                value.rule = self.rule()
                self.summary = value
                self.listener.snapshot = value
                self.usage.load()
                if let dir = self.folder, Date().timeIntervalSince(self.lastExport ?? .distantPast) >= 28 {
                    do {
                        var export = value
                        self.usage.apply(to: &export)
                        export.usageCheck = nil
                        let blob = try pair.seal(export)
                        try await Task.detached(priority: .utility) {
                            try SnapshotFolder.write(blob, in: dir)
                        }.value
                        guard token == self.generation else { return }
                        self.lastExport = Date()
                        self.folderText = "Saved at " + Date().formatted(date: .omitted, time: .shortened)
                    } catch {
                        if token == self.generation { self.folderText = "Update failed. Check the folder." }
                    }
                }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: ScrollView { MacLinkView(link: self) }.frame(width: 550, height: 540))
            host.sizingOptions = []
            let panel = NSWindow(contentViewController: host)
            panel.title = "Noctal for iPhone"
            panel.styleMask = [.titled, .closable, .miniaturizable]
            panel.isReleasedWhenClosed = false
            panel.sharingType = .none
            window = panel
            panel.setContentSize(NSSize(width: 550, height: 540))
            panel.center()
        }
        showCode = false
        findPhones()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MacLinkView: View {
    let link: MacLink
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Noctal for iPhone").font(.title2.bold())
                    Text(link.pair == nil ? "Your Mac is not sharing." : link.network)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let pair = link.pair { Text(pair.shortID).font(.body.monospaced()).foregroundStyle(.secondary) }
            }
            Divider()
            if let pair = link.pair {
                if link.showCode {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Private pairing code").font(.headline)
                        Text(pair.code).font(.body.monospaced()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("In Noctal on iPhone, tap Pair with Mac and enter the full code. Anyone with the code can read reports and control Noctal.")
                        HStack {
                            Button(link.copied ? "Copied for 60s" : "Copy code") { link.copyPairingCode() }
                            Button("Hide code") { link.reveal(false) }
                        }
                    }
                } else {
                    HStack {
                        Button("Show pairing code") { link.reveal(true) }.buttonStyle(.borderedProminent)
                        Button("Reconnect") { link.tryAgain() }
                        Spacer()
                        if let summary = link.summary {
                            Text("\(summary.running.count) active · \(summary.captured.formatted(date: .omitted,time:.standard))")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                TrustedPhones(link: link)
                Text("Your paired phone can turn Noctal on or off, put this Mac to sleep, change every Noctal setting, and ask for a summary of a chat, written on this Mac.").font(.caption).foregroundStyle(.secondary)
                Toggle("Include chat titles", isOn: Binding(get: { link.titles }, set: { link.includeTitles($0) }))
                Divider()
                Text("Away from this Wi-Fi").font(.headline)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Toggle("Reach this Mac from anywhere", isOn: Binding(get: { link.away }, set: { link.reachAway($0) }))
                        Spacer()
                        Text(link.awayText).foregroundStyle(.secondary)
                    }
                    Text("Your phone connects through an internet relay. Everything is encrypted with your pairing key first, so the relay can’t read it.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("With no internet, a phone close to this Mac connects to it directly. Keep Wi-Fi turned on for both.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let folder = link.folder {
                    Text(folder.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    HStack {
                        Text(link.folderText).foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop saving updates") { link.excludeFolder() }
                    }
                } else {
                    Text("You can also save an encrypted update every 30 seconds. Choose iCloud Drive here, then select the Insomnia folder on your phone.")
                    Button("Choose update folder…") { link.chooseFolder() }
                }
                Text("Your Mac needs to be awake. iCloud delivery can take longer. Stopping updates leaves the last encrypted file in the folder.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Stop sharing and forget pairing…", role: .destructive) { confirm = true }
            } else {
                Text("Check Codex and Claude from your phone.").font(.headline)
                Text("Share plan readings, active and recent coding sessions, and the current sleep rule. The paired phone can turn Noctal on or off, put this Mac to sleep, change Noctal’s settings and ask for chat summaries. Full chats, files and account credentials stay on this Mac.")
                Toggle("Include chat titles", isOn: Binding(get: { link.titles }, set: { link.includeTitles($0) }))
                Text("Pair on the same Wi-Fi with local network access. After that your phone also reaches this Mac from other networks, end-to-end encrypted.")
                    .foregroundStyle(.secondary)
                TrustedPhones(link: link)
                Button("Start sharing and show code") { link.enable() }
                    .buttonStyle(.borderedProminent)
            }
            if let message = link.problem { Text(message).foregroundStyle(.red) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 532, alignment: .topLeading)

        .onDisappear { link.reveal(false) }
        .confirmationDialog("Forget this pairing?",isPresented: $confirm) {
            Button("Forget pairing",role:.destructive) { link.forget() }
            Button("Cancel",role:.cancel) {}
        } message: { Text("This stops access to new updates on all paired devices. Previously saved snapshots remain on those devices.") }
    }
}

/// One button for each iPhone this Mac trusts and can reach.
private struct TrustedPhones: View {
    let link: MacLink

    var body: some View {
        if !link.phones.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(link.phones) { phone in
                    Button(link.handingTo == phone ? "Pairing…" : "Pair \(phone.name)") { link.pairPhone(phone) }
                        .disabled(link.handingTo != nil)
                }
                Text(link.handoffNote ?? "No code needed for an iPhone this Mac already trusts. Unlock it first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
struct PhoneControls {
    let manager: SessionManager
    let defaults: UserDefaults

    var rule: MacRule {
        let current = manager.session
        let saved = defaults.object(forKey: "weeklyCodexRemaining") as? Int ?? 35
        let left = (0...99).contains(saved) ? saved : 35
        let policy = current == nil ? manager.savedPhonePolicy : current?.stopPolicy
        let enabled = current != nil
        let power: MacRule.Power
        if manager.pendingEnd != nil || enabled != manager.state.sleepDisabledByUs {
            power = .restoring
        } else {
            power = enabled ? .on : .off
        }
        let duration = manager.config.maxDuration / 60
        let maxMinutes = duration.isFinite ? Int(min(43_200, max(1, duration))) : 43_200
        return MacRule(enabled: enabled,
            remaining: enabled ? current?.codexLimit.map { 100 - $0 } : (policy == nil ? left : nil),
            requiresIdle: enabled ? current?.waitsForAgents == true :
                (policy == nil && (defaults.object(forKey: "sleepEarlyWhenBothIdle") as? Bool ?? true)),
            leaseEnd: current?.stopAt ?? (current?.renewsLease == false ? current?.endsAt : nil),
            policy: policy, started: current?.startedAt, revision: current?.ruleRevision,
            maxDurationMinutes: maxMinutes, power: power)
    }

    func apply(_ request: PhoneRequest) async throws {
        let before = rule
        guard request.matches(before) else { throw MonitorSnapshot.ControlRejection.changed }
        if request.action == .refresh { return }
        guard before.power != .restoring else { throw MonitorSnapshot.ControlRejection.failed }

        switch request.action {
        case .refresh: return
        case .turnOff, .sleep:
            if request.action == .sleep && !before.enabled { return }
            guard before.enabled, case .restored = await manager.end(reason: .user),
                  !manager.isActive else { throw MonitorSnapshot.ControlRejection.failed }
            if let left = before.remaining {
                defaults.set(left, forKey: "weeklyCodexRemaining")
                defaults.set(before.requiresIdle, forKey: "sleepEarlyWhenBothIdle")
            }
        case .turnOn:
            guard !before.enabled, manager.phoneRuleReadable else { throw MonitorSnapshot.ControlRejection.failed }
            if let policy = before.policy {
                if case .endTime(let end) = policy.timing, end <= Date() {
                    throw MonitorSnapshot.ControlRejection.invalid
                }
                guard await manager.startsWithSavedPhonePolicy() else { throw MonitorSnapshot.ControlRejection.failed }
            } else if let left = before.remaining {
                await manager.sleepAtCodexRemaining(left, orAgentsIdle: before.requiresIdle)
                guard rule.enabled, rule.remaining == left, rule.requiresIdle == before.requiresIdle else {
                    throw MonitorSnapshot.ControlRejection.failed
                }
            }
        case .threshold:
            guard let target = request.target, (0...99).contains(target), before.remaining != nil else { throw LinkError.badRecord }
            if before.enabled {
                await manager.sleepAtCodexRemaining(target, orAgentsIdle: before.requiresIdle)
                guard rule.enabled, rule.remaining == target, rule.requiresIdle == before.requiresIdle else { throw LinkError.unavailable }
            }
            defaults.set(target, forKey: "weeklyCodexRemaining")
            defaults.set(before.requiresIdle, forKey: "sleepEarlyWhenBothIdle")
        case .saveRule:
            guard let policy = request.policy else { throw MonitorSnapshot.ControlRejection.invalid }
            if let rejection = await manager.savePhonePolicy(policy) { throw rejection }
        }
    }
}
