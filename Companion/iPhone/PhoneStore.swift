import Foundation
import Observation
@preconcurrency import Network

enum SourceKind: String { case sample = "Example", local = "Wi-Fi", drive = "Folder", saved = "Saved" }
enum Pane: Identifiable {
    case account(AgentName), item(WorkItem), settings, sleep
    var id: String {
        switch self {
        case let .account(agent): agent.rawValue
        case let .item(item): item.id
        case .settings: "settings"
        case .sleep: "sleep"
        }
    }
}

@Observable @MainActor
final class PhoneStore {
    private(set) var pair: PhonePair?
    private(set) var data = OnPhone()
    private(set) var isSample = false
    private(set) var source = SourceKind.saved
    private(set) var busy = false
    private(set) var lastFailure: String?
    private(set) var hasFolder = false
    private(set) var revision = UUID()
    private(set) var canRetryKey = false
    var presenting: Pane?
    var scanning = false
    var problem: String?
    /// Every earlier chat, not only the latest few.
    var showRecent = false
    enum Page: Hashable { case mac, usage }
    var page = Page.mac
    @ObservationIgnored private var cachedDestination: NWEndpoint?
    @ObservationIgnored private var pendingRefresh: UUID?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var lastCacheWrite: Date?
    private(set) var foreground = false
    private(set) var verifiedLocally = false
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private let bookmarkKey = "insomnia.updateBookmark"
    @ObservationIgnored private let cacheFile = URL.applicationSupportDirectory
        .appending(path:"Phone",directoryHint:.isDirectory).appending(path:"readings.data")
    var snapshot: MonitorSnapshot? { data.last }
    var connected: Bool { pair != nil || isSample }
    var menuCode: String { pair?.shortID ?? "" }
    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var testPort: NWEndpoint.Port?
    #endif
    init() {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--insomnia-example") {
            let stamp = args.contains("--tour") ? Calendar.current.date(bySettingHour:9,minute:41,second:0,of:Date()) ?? Date() : Date()
            enterExample(idle: args.contains("--idle"), at:stamp)
            if args.contains("--off") { data.last?.rule = SampleMac.rule(on: false) }
            if args.contains("--analytics") { page = .usage }
            showRecent = args.contains("--recent")
            if args.contains("--claude") { presenting = .account(.claude) }
            if args.contains("--codex") { presenting = .account(.codex) }
            if args.contains("--chat"), let item = snapshot?.codex.jobs.first { presenting = .item(item) }
            if let item = snapshot?.allJobs.first(where: { args.contains("--" + $0.id) }) { presenting = .item(item) }
            if args.contains("--rule") { presenting = .sleep }
            if args.contains("--settings") { presenting = .settings }
            // The last known state of a Mac that has stopped answering.
            if args.contains("--offline") { isSample = false; source = .saved; lastFailure = "Your Mac isn’t answering." }
            return
        }
        // The first launch, without asking the simulator's keychain.
        if args.contains("--insomnia-welcome") {
            scanning = args.contains("--code")
            if args.contains("--looking") { pair = .random() }
            return
        }
        if args.contains("--insomnia-transport-test") {
            // A temporary local integration test provides a disposable key.
            let path = URL.documentsDirectory.appending(path: "temporary-test.json")
            if let bytes = try? Data(contentsOf: path), let record = try? JSONDecoder().decode([String:String].self, from: bytes),
               let code = record["key"], let address = record["port"],let n = UInt16(address), let port = NWEndpoint.Port(rawValue:n) {
                try? FileManager.default.removeItem(at: path)
                testPort = port
                pair = try? PhonePair(code: code)
            }
            return
        }
        #endif
        loadPair()

    }

    func loadPair() {
        do {
            pair = try PairStore.load()
            canRetryKey = false
            hasFolder = UserDefaults.standard.data(forKey: bookmarkKey) != nil
            if let pair, let bytes = try? Data(contentsOf: cacheFile),
               let previous = try? JSONDecoder().decode(OnPhone.self, from: pair.unpackCache(bytes)),
               let last = previous.last, (try? last.checked(at: Date())) != nil {
                data = previous
            }
            refreshLifecycle()
        } catch {
            canRetryKey = true
            problem = error.localizedDescription
        }
    }

    func enterExample(idle: Bool = false, at stamp: Date = Date()) {
        guard pair == nil else { return }
        data = SampleMac.example(at:stamp,idle:idle)
        isSample = true
        source = .sample
        showRecent = idle
        refreshLifecycle()
    }

    private func refreshLifecycle() {
        revision = UUID()
        commandTask?.cancel()
        verifiedLocally = false
        lastCacheWrite = nil
        controlNote = nil
        refreshNote = nil
        cachedDestination = nil
        lastFailure = nil
        pendingRefresh = nil
        busy = false
    }
    func attach(code: String) {
        guard pair == nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let key = try PhonePair(code: code)
            try PairStore.store(key)
            isSample = false
            data = OnPhone()
            source = .saved
            showRecent = false
            pair = key
            scanning = false
            presenting = nil
            refreshLifecycle()
        } catch {
            scanning = false
            problem = error.localizedDescription
        }
    }
    func unlink() {
        if !isSample {
            do { try PairStore.clear() } catch { problem = error.localizedDescription; return }
            try? FileManager.default.removeItem(at: cacheFile)
            UserDefaults.standard.removeObject(forKey:bookmarkKey)
        }
        pair = nil
        isSample = false
        page = .mac
        hasFolder = false
        data = OnPhone()
        presenting = nil
        showRecent = false
        source = .saved
        refreshLifecycle()
    }
    func stopFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        hasFolder = false
        refreshLifecycle()
    }
    func setFolder(_ directory: URL) async {
        guard let pair, !isSample else { return }
        let epoch = revision
        guard directory.startAccessingSecurityScopedResource() else {
            problem = LinkError.cannotOpen.localizedDescription
            return
        }
        defer { directory.stopAccessingSecurityScopedResource() }
        do {
            let bookmark = try directory.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,relativeTo: nil)
            let snapshot = try await Task.detached(priority: .userInitiated) {
                try pair.open(SnapshotFolder.read(in: directory))
            }.value
            guard revision == epoch else { return }
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            hasFolder = true
            refreshLifecycle()
            if snapshot.captured >= (data.last?.captured ?? .distantPast) {
                try accept(snapshot, from: .drive, key:pair)
            }
        } catch { problem = (error as? LinkError ?? .cannotOpen).localizedDescription }
    }
    private func accept(_ report: MonitorSnapshot, from latestSource: SourceKind, key: PhonePair) throws {
        let previous = data.last
        var report = report
        report.rejection = nil
        try data.update(report)
        source = latestSource
        lastFailure = nil
        verifiedLocally = latestSource == .local
        if previous?.captured == report.captured { return }
        #if DEBUG && targetEnvironment(simulator)
        if testPort != nil {
            // Test evidence contains only aggregate counts, never titles or keys.
            let proof = "verified \(report.codex.jobs.count) \(report.claude.jobs.count) \(report.running.count)"
            try? proof.write(to: URL.documentsDirectory.appending(path: "transport-ok.txt"), atomically: true, encoding:.utf8)
            return
        }
        #endif
        if previous?.rule == report.rule, let lastCacheWrite,
           Date().timeIntervalSince(lastCacheWrite) < 60 { return }
        do {
            var parent = cacheFile.deletingLastPathComponent()
            try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try parent.setResourceValues(properties)
            let blob = try key.sealCache(JSONEncoder().encode(data))
            try blob.write(to: cacheFile, options:[.atomic,.completeFileProtection])
            lastCacheWrite = Date()
        } catch { problem = "The reading couldn’t be saved on this iPhone." }
    }

    private func destination(for pair: PhonePair) async throws -> NWEndpoint {
        #if DEBUG && targetEnvironment(simulator)
        if let testPort { return .hostPort(host:"127.0.0.1",port:testPort) }
        #endif
        if let cachedDestination { return cachedDestination }
        return try await LiveLink.find(pair)
    }

    private func local(_ pair: PhonePair, force: Bool) async throws -> MonitorSnapshot {
        let target = try await destination(for: pair)
        try Task.checkCancellation()
        let request = force ? PhoneRequest(.refresh, rule: .init(enabled: false, remaining: nil,
            requiresIdle: false, leaseEnd: nil)) : nil
        let report = try await LiveLink.receive(pair:pair,from:target,request:request)
        try Task.checkCancellation()
        if self.pair?.identifier == pair.identifier { cachedDestination = target }
        return report
    }
    private func remote(_ pair: PhonePair) async throws -> MonitorSnapshot {
        guard let bookmark = UserDefaults.standard.data(forKey:bookmarkKey) else { throw LinkError.cannotOpen }
        return try await Task.detached(priority:.utility) {
            var stale = false
            let directory = try URL(resolvingBookmarkData:bookmark,options:[.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale)
            guard directory.startAccessingSecurityScopedResource() else { throw LinkError.cannotOpen }
            defer { directory.stopAccessingSecurityScopedResource() }
            return try pair.open(SnapshotFolder.read(in:directory))
        }.value
    }
    private(set) var sending = false
    private(set) var controlNote: String?
    private(set) var refreshNote: String?
    func isLive(at now: Date) -> Bool {
        foreground && verifiedLocally && source == .local && lastFailure == nil && snapshot?.isCurrent(at: now) == true
    }

    var allowsControl: Bool {
        isSample || isLive(at: Date()) && snapshot?.rule.power != nil && snapshot?.rule.power != .restoring
    }

    func setForeground(_ active: Bool) {
        foreground = active
        verifiedLocally = false
        cachedDestination = nil
        if !active {
            commandTask?.cancel()
            pendingRefresh = nil
            busy = false
        }
    }

    /// The demo has no Mac, so it answers for itself after a moment.
    private func pretend(_ action: PhoneRequest.Action, policy: StopPolicy?) {
        guard !sending, let rule = snapshot?.rule else { return }
        let rev = revision
        sending = true
        commandTask = Task {
            defer { sending = false }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, revision == rev, isSample else { return }
            data.last?.rule = SampleMac.rule(on: action == .turnOn || (action != .turnOff && rule.keepsAwake),
                                             policy: policy ?? rule.selectedPolicy)
        }
    }

    func send(_ action: PhoneRequest.Action, policy: StopPolicy? = nil, expecting rule: MacRule) {
        if isSample { pretend(action, policy: policy); return }
        guard let pair, allowsControl, !sending, rule == snapshot?.rule else {
            controlNote = "The Mac changed or disconnected. Check its current state before trying again."
            return
        }
        let rev = revision
        sending = true
        controlNote = nil
        pendingRefresh = nil
        busy = false
        commandTask = Task {
            var needsRefresh = false
            defer {
                sending = false
                if needsRefresh && foreground && !Task.isCancelled {
                    Task { await refresh(force: true) }
                }
            }
            do {
                let endpoint = try await destination(for: pair)
                try Task.checkCancellation()
                guard revision == rev, foreground else { return }
                let request = PhoneRequest(control: action, rule: rule, policy: policy)
                let report = try await LiveLink.receive(pair: pair, from: endpoint, request: request)
                try Task.checkCancellation()
                guard revision == rev, foreground else { return }
                try accept(report, from: .local, key: pair)
                cachedDestination = endpoint
                if let rejection = report.rejection {
                    controlNote = rejection.message
                } else {
                    controlNote = "Confirmed by your Mac · " + Copy.date(report.captured)
                }
            } catch {
                guard revision == rev else { return }
                cachedDestination = nil
                verifiedLocally = false
                controlNote = "Change unconfirmed. Check the latest Mac state before trying again."
                lastFailure = "Waiting for an update from your Mac."
                needsRefresh = true
            }
        }
    }

    func refresh(force: Bool = false) async {
        guard foreground, !sending, let pair, pendingRefresh == nil, !isSample else { return }
        let token = UUID()
        pendingRefresh = token
        busy = true
        defer {
            if pendingRefresh == token {
                pendingRefresh = nil
                busy = false
            }
        }
        do {
            let report = try await local(pair, force: force)
            guard pendingRefresh == token, !Task.isCancelled, foreground else { return }
            try accept(report,from:.local,key:pair)
            if force {
                refreshNote = "Mac checked. Usage reflects the latest local readings available."
            }
            return
        } catch {
            guard pendingRefresh == token, !Task.isCancelled, foreground else { return }
            cachedDestination = nil
            verifiedLocally = false
            if force { refreshNote = "Couldn’t refresh over Wi-Fi." }
            if !hasFolder {
                lastFailure = (error as? LinkError ?? .unavailable).localizedDescription
                return
            }
        }
        do {
            let snapshot = try await remote(pair)
            guard pendingRefresh == token, !Task.isCancelled, foreground else { return }
            try accept(snapshot,from:.drive,key:pair)
        } catch {
            if pendingRefresh == token && !Task.isCancelled {
                lastFailure = (error as? LinkError ?? .cannotOpen).localizedDescription
            }
        }
    }

    func sync() async {
        guard pair != nil, !isSample else { return }
        let monitor = NWPathMonitor()
        struct LocalPath: Equatable, Sendable {
            let available: Bool
            let interfaces: [String]
        }
        let paths = AsyncStream<LocalPath>(bufferingPolicy: .bufferingNewest(1)) { stream in
            monitor.pathUpdateHandler = { path in
                let interfaces = path.availableInterfaces.filter {
                    ($0.type == .wifi || $0.type == .wiredEthernet) && path.usesInterfaceType($0.type)
                }.map(\.name).sorted()
                stream.yield(LocalPath(available: path.status == .satisfied && !interfaces.isEmpty,
                                       interfaces: interfaces))
            }
        }
        monitor.start(queue: .global(qos: .utility))
        let reconnect = Task {
            var previous: LocalPath?
            for await path in paths {
                guard foreground, !Task.isCancelled else { break }
                let changed = previous != nil && previous != path
                previous = path
                guard changed else { continue }
                verifiedLocally = false
                cachedDestination = nil
                if !path.available {
                    lastFailure = "Network disconnected. Showing the last successful update."
                    continue
                }
                while (busy || sending) && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if !Task.isCancelled { await refresh(force: true) }
            }
        }
        defer { monitor.cancel(); reconnect.cancel() }

        var misses = 0
        var first = true
        while !Task.isCancelled && foreground {
            await refresh(force: first)
            first = false
            misses = verifiedLocally ? 0 : min(3, misses + 1)
            let delay = misses == 0 ? 18 : min(60, 15 * (1 << (misses - 1)))
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension PhoneStore {
    func exerciseControlsForSimulator() async {
        guard testPort != nil, ProcessInfo.processInfo.arguments.contains("--insomnia-control-test") else { return }
        let output = URL.documentsDirectory.appending(path: "controls-ok.txt")
        func wait(for condition: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        func record(_ text: String) {
            try? text.write(to: output, atomically: true, encoding: .utf8)
        }
        guard await wait(for: { allowsControl }), let initial = snapshot,
              initial.codex.windows.count == 1, initial.claude.windows.count == 1,
              initial.rule.power == .off else { record("initial refresh failed"); return }
        send(.saveRule, policy: .init(idleSeconds: 1), expecting: initial.rule)
        guard await wait(for: { !sending }), controlNote == MonitorSnapshot.ControlRejection.invalid.message
        else { record("validation response missing"); return }

        let policy = StopPolicy(timing: .duration(minutes: 90), codex: .init(remaining: 20, window: 10_080),
                                claude: .init(remaining: 25, window: 300), idleSeconds: 45)
        send(.saveRule, policy: policy, expecting: initial.rule)
        guard await wait(for: { !sending }), let saved = snapshot, saved.rule.policy == policy,
              saved.rule.power == .off else { record("rule save failed"); return }
        send(.turnOn, expecting: saved.rule)
        guard await wait(for: { !sending }), let running = snapshot, running.rule.power == .on,
              running.rule.leaseEnd != nil else { record("power on failed"); return }

        await refresh(force: true)
        guard !allowsControl, snapshot?.rule.power == .on else { record("failed to mark offline data"); return }
        for _ in 0..<12 {
            if allowsControl { break }
            try? await Task.sleep(for: .milliseconds(250))
            await refresh(force: true)
        }
        guard allowsControl, let reconnected = snapshot, reconnected.rule.power == .on,
              reconnected.captured > running.captured else { record("reconnect failed"); return }
        setForeground(false)
        await refresh(force: true)
        guard !allowsControl, snapshot?.captured == reconnected.captured else { record("inactive refresh"); return }
        setForeground(true)
        await refresh(force: true)
        guard allowsControl, let current = snapshot, current.captured > reconnected.captured else {
            record("foreground refresh failed")
            return
        }

        send(.turnOff, expecting: current.rule)
        guard await wait(for: { !sending }), snapshot?.rule.power == .off, snapshot?.rule.policy == policy
        else { record("power off failed"); return }
        presenting = .sleep
        record("verified controls, both usage reports, rejected rule, disconnect, reconnect, inactive gate and foreground refresh")
    }
}
#endif
