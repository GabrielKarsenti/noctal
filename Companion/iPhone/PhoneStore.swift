import Foundation
import Observation
@preconcurrency import Network

enum SourceKind: String {
    case sample = "Example", local = "Wi-Fi", relay = "Internet", nearby = "Nearby", drive = "Folder", saved = "Saved"
    var symbol: String {
        switch self {
        case .relay: "globe"
        case .nearby: "dot.radiowaves.left.and.right"
        default: "wifi"
        }
    }
    /// Straight from the Mac, so its state is current and it takes changes.
    var direct: Bool { self == .local || self == .relay || self == .nearby }
}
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
    enum Page: Hashable { case mac, usage, settings }
    var page = Page.mac
    /// How the Mac was last reached.
    private enum Road { case wifi(NWEndpoint), relay, nearby(NWEndpoint) }
    @ObservationIgnored private var road: Road?
    @ObservationIgnored private var relay: RelayClient?
    @ObservationIgnored private var onLocalNetwork = true
    @ObservationIgnored private var online = true
    /// The last answer came straight from the Mac, so look there first next time.
    @ObservationIgnored private var nearbyLast = false
    @ObservationIgnored private var pendingRefresh: UUID?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var lastCacheWrite: Date?
    private(set) var foreground = false
    private(set) var verified = false
    /// Chat summaries. Kept in memory only.
    private(set) var updates: [String: ChatNote] = [:]
    /// Set once the Mac agrees to sleep, until it answers again.
    private(set) var asleepSince: Date?
    /// The Mac's settings as it last sent them. Kept in memory only.
    private(set) var macReply: SettingsReply?
    /// The same with the person's newest changes, which may still be on their way.
    private var wantedSettings = MacSettings.unread
    private(set) var settingsNote: String?
    private(set) var savingSettings = false
    @ObservationIgnored private var hotspotPassword: String?
    @ObservationIgnored private var settingsTask: Task<Void, Never>?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private let bookmarkKey = "insomnia.updateBookmark"
    @ObservationIgnored private let cacheFile = URL.applicationSupportDirectory
        .appending(path:"Phone",directoryHint:.isDirectory).appending(path:"readings.data")
    var snapshot: MonitorSnapshot? { data.last }
    var connected: Bool { pair != nil || isSample }
    var menuCode: String { pair?.shortID ?? "" }
    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var testRoad: Road?
    #endif
    init() {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--insomnia-example") {
            let stamp = args.contains("--tour") ? Calendar.current.date(bySettingHour:9,minute:41,second:0,of:Date()) ?? Date() : Date()
            enterExample(idle: args.contains("--idle"), at:stamp)
            if args.contains("--off") { data.last?.rule = SampleMac.rule(on: false) }
            if args.contains("--analytics") { page = .usage }
            if args.contains("--mac-settings") { page = .settings }
            if args.contains("--asleep") { data.last?.rule = SampleMac.rule(on: false); asleepSince = stamp }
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
                testRoad = record["relay"] == nil ? .wifi(.hostPort(host:"127.0.0.1",port:port)) : .relay
                pair = try? PhonePair(code: code)
            }
            return
        }
        #endif
        loadPair()
        takeHandoff()
    }

    /// Uses a pairing the Mac left over the trusted device link, once.
    private func takeHandoff() {
        let file = URL.homeDirectory.appending(path: PhonePair.handoffPath)
        guard let code = try? String(contentsOf: file, encoding: .utf8) else { return }
        if let key = try? PhonePair(code: code), key.identifier != pair?.identifier {
            if pair != nil { unlink() }
            attach(code: code)
            // Keep it for the next time the app opens if the keychain was locked.
            guard pair?.identifier == key.identifier else { return }
        }
        try? FileManager.default.removeItem(at: file)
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
        updates = [:]
        asleepSince = nil
        settingsTask?.cancel()
        settingsTask = nil
        savingSettings = false
        macReply = nil
        wantedSettings = .unread
        settingsNote = nil
        hotspotPassword = nil
        dropRelay()
        commandTask?.cancel()
        verified = false
        lastCacheWrite = nil
        controlNote = nil
        refreshNote = nil
        road = nil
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
        verified = latestSource.direct
        // It sleeps a moment after saying it will.
        if verified, let asleepSince, Date().timeIntervalSince(asleepSince) > 8 { self.asleepSince = nil }
        if previous?.captured == report.captured { return }
        #if DEBUG && targetEnvironment(simulator)
        if testRoad != nil {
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

    // MARK: Reaching the Mac

    /// Wi-Fi when the Mac is on it, the relay otherwise, and straight to the
    /// Mac when it's close by and there is no internet. Each starts a moment
    /// after the one before, so being at home nearly always means Wi-Fi.
    private func findRoad(_ pair: PhonePair) async throws -> Road {
        #if DEBUG && targetEnvironment(simulator)
        if let testRoad {
            if case .relay = testRoad { try await relayClient(pair).connect() }
            return testRoad
        }
        #endif
        if let road { return road }
        // Tries the direct connection while both devices are still on Wi-Fi.
        if ProcessInfo.processInfo.arguments.contains("--nearby-only") {
            return .nearby(try await LiveLink.find(pair, nearby: true, only: true))
        }
        // Not a task group: that would hold up the first answer until the
        // slower searches had wound down.
        let (answers, search) = AsyncStream.makeStream(of: Road?.self)
        var searches: [Task<Void, Never>] = []
        func look(after delay: Duration, _ way: @escaping @Sendable () async throws -> Road) {
            searches.append(Task {
                do { try await Task.sleep(for: delay) } catch { return }
                search.yield(try? await way())
            })
        }
        defer {
            searches.forEach { $0.cancel() }
            search.finish()
        }
        let nearbyFirst = nearbyLast || !online
        if onLocalNetwork { look(after: .zero) { .wifi(try await LiveLink.find(pair)) } }
        if online {
            // The relay lets the phone in even when the Mac is offline, so it
            // waits its turn if the Mac last answered directly.
            let relay = relayClient(pair)
            look(after: nearbyFirst ? .seconds(4) : onLocalNetwork ? .milliseconds(900) : .zero) {
                try await relay.connect()
                return .relay
            }
        }
        look(after: nearbyFirst ? .zero : .seconds(2)) { .nearby(try await LiveLink.find(pair, nearby: true)) }
        var misses = 0
        for await answer in answers {
            if let answer { return answer }
            misses += 1
            if misses == searches.count { break }
        }
        throw LinkError.unavailable
    }
    private func relayClient(_ pair: PhonePair) -> RelayClient {
        if let relay { return relay }
        let client = RelayClient(pair: pair, side: .phone)
        relay = client
        return client
    }
    private func dropRelay() {
        if let relay { Task { await relay.close() } }
        relay = nil
    }

    /// Runs one exchange. Without `retries`, an uncertain outcome is never repeated.
    private func exchange<Answer: Sendable>(_ pair: PhonePair, retries: Bool,
                                            _ body: (any LinkStream, Double) async throws -> Answer) async throws -> (Answer, SourceKind) {
        let first = try await findRoad(pair)
        try Task.checkCancellation()
        // A quiet relay often means the Mac is offline, so start looking close by.
        var spare: Task<NWEndpoint, any Error>?
        if retries, case .relay = first {
            spare = Task {
                try await Task.sleep(for: .seconds(3))
                return try await LiveLink.find(pair, nearby: true)
            }
        }
        defer { spare?.cancel() }
        do { return try await travel(first, pair, body) } catch {
            road = nil
            #if DEBUG && targetEnvironment(simulator)
            if testRoad != nil { throw error }
            #endif
            guard retries, !Task.isCancelled, foreground else { throw error }
            // Another way may still work: the Wi-Fi can block devices from
            // seeing each other, the relay can be down, and either can be offline.
            let second: Road
            if let spare {
                second = .nearby(try await spare.value)
            } else if online, (try? await relayClient(pair).connect()) != nil {
                second = .relay
            } else {
                second = .nearby(try await LiveLink.find(pair, nearby: true))
            }
            try Task.checkCancellation()
            return try await travel(second, pair, body)
        }
    }
    private func travel<Answer: Sendable>(_ road: Road, _ pair: PhonePair,
                                          _ body: (any LinkStream, Double) async throws -> Answer) async throws -> (Answer, SourceKind) {
        let answer: Answer, source: SourceKind
        switch road {
        case .wifi(let endpoint): answer = try await body(WifiStream(to: endpoint), 6); source = .local
        case .relay: answer = try await body(relayClient(pair).open(), 10); source = .relay
        case .nearby(let endpoint): answer = try await body(WifiStream(to: endpoint, nearby: true), 10); source = .nearby
        }
        try Task.checkCancellation()
        if self.pair?.identifier == pair.identifier, foreground {
            self.road = road
            nearbyLast = source == .nearby
        }
        return (answer, source)
    }

    private func direct(_ pair: PhonePair, force: Bool) async throws -> (MonitorSnapshot, SourceKind) {
        let request = force ? PhoneRequest(.refresh, rule: .init(enabled: false, remaining: nil,
            requiresIdle: false, leaseEnd: nil)) : nil
        return try await exchange(pair, retries: true) { stream, seconds in
            try await LiveLink.receive(pair: pair, over: stream, request: request, seconds: seconds)
        }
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
    /// The same, unless it only says that all went well.
    var controlProblem: String? { controlConfirmed ? nil : controlNote }
    private var controlConfirmed = false
    private(set) var refreshNote: String?
    func isLive(at now: Date) -> Bool {
        foreground && verified && source.direct && lastFailure == nil && asleepSince == nil && snapshot?.isCurrent(at: now) == true
    }

    var allowsControl: Bool {
        isSample || isLive(at: Date()) && snapshot?.rule.power != nil && snapshot?.rule.power != .restoring
    }

    func setForeground(_ active: Bool) {
        if active { takeHandoff() }
        foreground = active
        verified = false
        road = nil
        if !active {
            commandTask?.cancel()
            pendingRefresh = nil
            busy = false
            refreshNote = nil
            dropRelay()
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
            let off = action == .turnOff || action == .sleep
            data.last?.rule = SampleMac.rule(on: action == .turnOn || (!off && rule.keepsAwake),
                                             policy: policy ?? rule.selectedPolicy)
            if action == .sleep { asleepSince = Date() }
        }
    }

    func send(_ action: PhoneRequest.Action, policy: StopPolicy? = nil, expecting rule: MacRule) {
        if isSample { pretend(action, policy: policy); return }
        guard let pair, allowsControl, !sending, rule == snapshot?.rule else {
            controlNote = "The Mac changed or disconnected. Check its current state before trying again."
            controlConfirmed = false
            return
        }
        let rev = revision
        sending = true
        controlNote = nil
        controlConfirmed = false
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
                let request = PhoneRequest(control: action, rule: rule, policy: policy)
                let (report, source) = try await exchange(pair, retries: false) { stream, seconds in
                    try await LiveLink.receive(pair: pair, over: stream, request: request, seconds: seconds)
                }
                guard revision == rev, foreground else { return }
                try accept(report, from: source, key: pair)
                if let rejection = report.rejection {
                    controlNote = rejection.message
                } else if action == .sleep {
                    asleepSince = Date()
                } else {
                    controlNote = "Confirmed by your Mac · " + Copy.date(report.captured)
                    controlConfirmed = true
                }
            } catch {
                guard revision == rev else { return }
                road = nil
                verified = false
                controlNote = "Change unconfirmed. Check the latest Mac state before trying again."
                lastFailure = "Waiting for an update from your Mac."
                needsRefresh = true
            }
        }
    }

    func refresh(force: Bool = false) async {
        if isSample { asleepSince = nil }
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
            let (report, source) = try await direct(pair, force: force)
            guard pendingRefresh == token, !Task.isCancelled, foreground else { return }
            try accept(report,from:source,key:pair)
            return
        } catch {
            guard pendingRefresh == token, !Task.isCancelled, foreground else { return }
            road = nil
            verified = false
            if force { refreshNote = "Couldn’t reach your Mac to refresh." }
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

    /// Asks the Mac for new numbers from Codex and Claude and waits for them.
    func refreshUsage() async {
        await refresh(force: true)
        for _ in 0..<20 {
            guard verified, let check = snapshot?.usageCheck else { return }
            refreshNote = Self.note(check)
            guard check.running else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            await refresh()
        }
    }
    private static func note(_ check: MonitorSnapshot.UsageCheck) -> String {
        if check.running { return "Your Mac is getting new numbers…" }
        if check.failed.isEmpty { return "Your Mac checked with Codex and Claude." }
        return "\(check.failed.map(\.rawValue).formatted(.list(type: .and))) didn’t give your Mac a new number, so this is the last one it has."
    }

    func sync() async {
        guard pair != nil, !isSample else { return }
        let monitor = NWPathMonitor()
        struct LocalPath: Equatable, Sendable {
            let available: Bool
            let local: Bool
            let interfaces: [String]
        }
        let paths = AsyncStream<LocalPath>(bufferingPolicy: .bufferingNewest(1)) { stream in
            monitor.pathUpdateHandler = { path in
                let used = path.availableInterfaces.filter { path.usesInterfaceType($0.type) }
                stream.yield(LocalPath(available: path.status == .satisfied,
                                       local: used.contains { $0.type == .wifi || $0.type == .wiredEthernet },
                                       interfaces: used.map(\.name).sorted()))
            }
        }
        monitor.start(queue: .global(qos: .utility))
        let reconnect = Task {
            var previous: LocalPath?
            for await path in paths {
                guard foreground, !Task.isCancelled else { break }
                let changed = previous != nil && previous != path
                previous = path
                onLocalNetwork = path.local
                online = path.available
                guard changed else { continue }
                verified = false
                road = nil
                dropRelay()
                if !path.available {
                    lastFailure = "No network. Looking for your Mac close by."
                }
                while (busy || sending) && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if !Task.isCancelled { await refreshUsage() }
            }
        }
        defer { monitor.cancel(); reconnect.cancel() }

        var misses = 0
        var first = true
        while !Task.isCancelled && foreground {
            if first { await refreshUsage() } else { await refresh() }
            first = false
            misses = verified ? 0 : min(3, misses + 1)
            let delay = misses == 0 ? 18 : min(60, 15 * (1 << (misses - 1)))
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
        }
    }
}

/// What the phone knows about one chat beyond the Mac's report.
struct ChatNote: Equatable {
    var update: ChatUpdate?
    var working = false
    var problem: String?
}

// MARK: Summaries

extension PhoneStore {
    /// Asks the Mac's on-device model what happened in a chat.
    func summarize(_ chat: String) {
        guard updates[chat]?.working != true else { return }
        updates[chat] = ChatNote(update: updates[chat]?.update, working: true)
        let rev = revision
        Task {
            var result = ChatNote(update: updates[chat]?.update)
            if isSample {
                try? await Task.sleep(for: .seconds(1.2))
                result.update = SampleMac.update(for: chat, at: snapshot?.captured ?? Date())
            } else {
                let reply = await follow(ChatRequest(ask: .summary, chat: chat, job: UUID()), rev) { reply in
                    // An older summary is worth reading while the new one is written.
                    if let known = reply.summary, reply.working { updates[chat]?.update = known }
                    return !reply.working
                }
                result.update = reply?.summary ?? updates[chat]?.update
                result.problem = reply == nil ? "Your Mac didn’t finish the summary. Try again." : reply?.problem
            }
            if revision == rev { updates[chat] = result }
        }
    }

    /// Asks the same question until `done`, riding out short gaps in the connection.
    private func follow(_ request: ChatRequest, _ rev: UUID, tries: Int = 90, done: (ChatReply) -> Bool) async -> ChatReply? {
        var failures = 0
        for attempt in 0..<tries {
            guard let pair, revision == rev else { return nil }
            if foreground {
                do {
                    let reply = try await exchange(pair, retries: true) { stream, seconds in
                        try await LiveLink.ask(request, pair: pair, over: stream, seconds: seconds)
                    }.0
                    failures = 0
                    if done(reply) { return reply }
                } catch {
                    failures += 1
                    if failures >= 4 { return nil }
                }
            }
            try? await Task.sleep(for: .seconds(attempt < 20 ? 1.2 : 3))
        }
        return nil
    }
}

// MARK: The Mac's settings

extension PhoneStore {
    /// Whether a change made now would reach the Mac.
    var takesSettings: Bool { isSample || isLive(at: Date()) }
    /// Older versions of Noctal on the Mac keep their settings to themselves.
    var offersSettings: Bool { snapshot?.offers?.settings == true }

    /// What the person sees and edits. Changes go to the Mac a moment later.
    var macSettings: MacSettings {
        get { wantedSettings }
        set {
            guard macReply != nil, newValue != wantedSettings else { return }
            wantedSettings = newValue
            saveSettings(after: .milliseconds(600))
        }
    }

    /// The name and password go together, because the Mac keeps one per network.
    func saveHotspot(_ name: String, password: String) {
        guard macReply != nil else { return }
        wantedSettings.hotspotName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        hotspotPassword = password.isEmpty ? nil : password
        saveSettings(after: .zero)
    }

    /// Shows what the Mac has now, keeping changes that are still on their way.
    func readSettings() async {
        guard offersSettings, !savingSettings, takesSettings else { return }
        let before = macReply
        // A save that started or finished meanwhile knows more than this does.
        guard let reply = await trade(SettingsRequest()), !savingSettings, macReply == before else { return }
        var next = reply.settings
        if let before { next.apply(from: before.settings, to: wantedSettings) }
        macReply = reply
        wantedSettings = next
    }

    private func saveSettings(after delay: Duration) {
        settingsNote = nil
        // A save on its way picks up newer changes when it's done.
        guard !savingSettings else { return }
        settingsTask?.cancel()
        settingsTask = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            savingSettings = true
            defer { if !Task.isCancelled { savingSettings = false } }
            while let before = macReply?.settings, hotspotPassword != nil || wantedSettings != before {
                let sent = wantedSettings, password = hotspotPassword
                hotspotPassword = nil
                let reply = await trade(.init(edit: .init(old: before, new: sent, hotspotPassword: password)))
                guard !Task.isCancelled else { return }
                guard let reply else {
                    wantedSettings = before
                    settingsNote = "Your Mac didn’t confirm that change. Check it once you’re connected again."
                    return
                }
                var next = reply.settings
                next.apply(from: sent, to: wantedSettings)
                macReply = reply
                wantedSettings = next
                settingsNote = reply.problem
            }
        }
    }

    /// Every edit names what it changes, so repeating one after a lost reply is safe.
    private func trade(_ request: SettingsRequest) async -> SettingsReply? {
        if isSample {
            try? await Task.sleep(for: .milliseconds(250))
            return SampleMac.answer(request, from: macReply?.settings)
        }
        guard let pair else { return nil }
        let rev = revision
        let reply = try? await exchange(pair, retries: true) { stream, seconds in
            try await LiveLink.settings(request, pair: pair, over: stream, seconds: seconds)
        }.0
        return revision == rev ? reply : nil
    }
}

#if DEBUG && targetEnvironment(simulator)
extension PhoneStore {
    func exerciseControlsForSimulator() async {
        guard testRoad != nil, ProcessInfo.processInfo.arguments.contains("--insomnia-control-test") else { return }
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

        if current.offers?.summaries == true {
            guard let chat = current.allJobs.first?.id else { record("no chat to ask about"); return }
            summarize(chat)
            guard await wait(for: { updates[chat]?.working == false }), updates[chat]?.update?.happened == "Tested the relay."
            else { record("summary failed: \(updates[chat]?.problem ?? "no answer")"); return }
        }
        if current.offers?.settings == true {
            await readSettings()
            guard let first = macReply?.settings else { record("settings didn’t arrive"); return }
            macSettings.mute = !first.mute
            macSettings.endFloor = 25
            macSettings.agentList.append("com.example.agent")
            guard await wait(for: { macReply?.settings.endFloor == 25 }), macReply?.settings == macSettings,
                  macSettings.mute != first.mute, macSettings.agentList == first.agentList + ["com.example.agent"], settingsNote == nil
            else { record("settings failed: \(settingsNote ?? "no answer")"); return }
            macSettings.tmuxTargets.append(String(repeating: "x", count: 101))
            guard await wait(for: { settingsNote != nil }), macSettings.tmuxTargets == first.tmuxTargets
            else { record("a bad setting was kept"); return }
        }

        send(.turnOff, expecting: snapshot?.rule ?? current.rule)
        guard await wait(for: { !sending }), snapshot?.rule.power == .off, snapshot?.rule.policy == policy
        else { record("power off failed"); return }
        if offersSettings {
            send(.sleep, expecting: snapshot?.rule ?? current.rule)
            guard await wait(for: { !sending }), asleepSince != nil, !allowsControl else { record("sleep failed: \(controlNote ?? "")"); return }
        }
        presenting = .sleep
        record("verified controls, settings, sleep, both usage reports, rejected rule, disconnect, reconnect, inactive gate and foreground refresh")
    }
}
#endif
