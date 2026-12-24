import Foundation
import Network
import Synchronization
import XCTest
@testable import Insomnia

extension PhoneSettings.Tools {
    /// Leaves the login item, the Keychain and the running apps alone.
    @MainActor static var harmless: Self {
        var tools = Self()
        tools.openAtLogin = { _ in }
        tools.savePassword = { _, _ in }
        tools.name = { "App \($0)" }
        tools.installed = { _ in true }
        tools.running = { [.init(bundleID: "com.example.open", name: "Open")] }
        tools.freezable = { $0.freezeAllApps ? ["Open"] : [] }
        tools.patience = .milliseconds(100)
        return tools
    }
}

@MainActor
final class PhoneSettingsTests: XCTestCase {
    private var h: Harness!
    private var sharing = PhoneSettings.Sharing(titles: false, away: true)
    override func setUp() async throws { h = Harness(); sharing = .init(titles: false, away: true) }
    override func tearDown() async throws { h.home.destroy() }

    private func phone(_ manager: SessionManager, _ tools: PhoneSettings.Tools) -> PhoneSettings {
        PhoneSettings(manager: manager, sharing: { self.sharing }, share: { self.sharing = $0 }, tools: tools)
    }
    private func read(_ phone: PhoneSettings) async -> MacSettings { await phone.answer(.init()).settings }
    private func change(_ phone: PhoneSettings, from old: MacSettings? = nil, password: String? = nil,
                        _ edit: (inout MacSettings) -> Void) async -> SettingsReply {
        var before = await read(phone)
        if let old { before = old }
        var after = before
        edit(&after)
        return await phone.answer(.init(edit: .init(old: before, new: after, hotspotPassword: password)))
    }

    func testEverySettingReachesTheMacAndSurvivesARestart() async throws {
        let m = h.makeManager(), phone = self.phone(m, .harmless)
        let first = await phone.answer(.init())
        XCTAssertNil(first.problem)
        XCTAssertEqual(first.running, [.init(id: "com.example.open", name: "Open")])
        let wanted = MacSettings(
            keepDisplayAwake: !first.settings.keepDisplayAwake, presets: [600, 5_400], defaultPreset: 5_400,
            darkenDisplay: !first.settings.darkenDisplay, lowPowerLidClosed: !first.settings.lowPowerLidClosed,
            mute: !first.settings.mute, pauseDocker: !first.settings.pauseDocker, freezeOthers: !first.settings.freezeOthers,
            freezeList: ["com.example.freeze"], agentList: ["com.example.agent"], lowPowerFloor: 55, endFloor: 20,
            thermalRules: !first.settings.thermalRules, hotspotName: "My phone", nudgeSeconds: 120, tmuxTargets: ["work:1.0"],
            launchAtLogin: !first.settings.launchAtLogin, includeTitles: true, reachAway: false)
        let reply = await phone.answer(.init(edit: .init(old: first.settings, new: wanted)))
        XCTAssertNil(reply.problem)
        XCTAssertEqual(reply.settings, wanted)
        XCTAssertEqual(sharing, .init(titles: true, away: false))
        XCTAssertEqual(reply.listed.map(\.name), ["App com.example.agent", "App com.example.freeze"])

        let config = try XCTUnwrap(h.store.loadConfig())
        XCTAssertEqual(config, m.config)
        XCTAssertEqual(config.presets, [600, 5_400])
        XCTAssertEqual(config.hotspotSSID, "My phone")
        let restarted = self.phone(h.makeManager(), .harmless)
        let again = await read(restarted)
        XCTAssertEqual(again, wanted)
    }

    func testAnOldEditKeepsWhatChangedOnTheMacAndCanBeRepeated() async throws {
        let m = h.makeManager(), phone = self.phone(m, .harmless)
        let seen = await read(phone)
        m.config.endFloor = 35
        m.config.agentList.append("com.example.mac")
        for _ in 0..<2 {
            let reply = await change(phone, from: seen) {
                $0.mute.toggle()
                $0.agentList.append("com.example.phone")
                $0.agentList.removeAll { $0 == seen.agentList.first }
            }
            XCTAssertNil(reply.problem)
            XCTAssertEqual(reply.settings.endFloor, 35)
            XCTAssertEqual(reply.settings.mute, !seen.mute)
            XCTAssertEqual(reply.settings.agentList, Array(seen.agentList.dropFirst()) + ["com.example.mac", "com.example.phone"])
        }
    }

    func testBadValuesChangeNothing() async throws {
        let m = h.makeManager(), phone = self.phone(m, .harmless)
        let before = m.config
        let edits: [(inout MacSettings) -> Void] = [
            { $0.freezeList.append("bad id; rm") }, { $0.agentList.append("") }, { $0.presets.append(30) }, { $0.presets.append(.max) },
            { $0.defaultPreset = -1 }, { $0.lowPowerFloor = 101 }, { $0.endFloor = -5 }, { $0.nudgeSeconds = 5 },
            { $0.tmuxTargets.append("a\nb") }, { $0.tmuxTargets.append("  ") }, { $0.hotspotName = String(repeating: "x", count: 33) },
            { $0.freezeList = (0..<201).map { "com.example.a\($0)" } }
        ]
        for (index, edit) in edits.enumerated() {
            let reply = await change(phone) { edit(&$0); $0.mute.toggle() }
            XCTAssertNotNil(reply.problem, "edit \(index)")
            XCTAssertEqual(m.config, before, "edit \(index)")
        }
        // A value that was already odd on the Mac doesn't block other changes.
        m.config.tmuxTargets = [String(repeating: "x", count: 150)]
        let reply = await change(phone) { $0.mute.toggle() }
        XCTAssertNil(reply.problem)
    }

    func testHotspotPasswordIsStoredFirstAndNeverSentBack() async throws {
        let saved = Mutex<[String]>([]), m = h.makeManager()
        var tools = PhoneSettings.Tools.harmless
        tools.savePassword = { network, password in saved.withLock { $0.append("\(network)=\(password)") } }
        let reply = await change(phone(m, tools), password: "hunter22") { $0.hotspotName = " Phone " }
        XCTAssertNil(reply.problem)
        XCTAssertEqual(saved.withLock { $0 }, ["Phone=hunter22"])
        XCTAssertEqual(m.config.hotspotSSID, "Phone")
        XCTAssertNil(try JSONEncoder().encode(reply).range(of: Data("hunter22".utf8)))

        struct Denied: Error {}
        tools.savePassword = { _, _ in throw Denied() }
        var failed = await change(phone(m, tools), password: "other") { $0.hotspotName = "New" }
        XCTAssertNotNil(failed.problem)
        XCTAssertEqual(failed.settings.hotspotName, "Phone", "a name never goes in without its password")
        // The Keychain asks the person at the Mac: the phone hears about it instead of waiting.
        tools.savePassword = { _, _ in Thread.sleep(forTimeInterval: 1) }
        failed = await change(phone(m, tools), password: "other") { $0.hotspotName = "New" }
        XCTAssertTrue(failed.problem?.contains("permission") == true)
        failed = await change(phone(m, tools), password: "other") { $0.hotspotName = "" }
        XCTAssertNotNil(failed.problem)
    }

    func testARefusedLoginItemIsReportedAndTheRestIsSaved() async throws {
        struct Refused: Error {}
        let m = h.makeManager()
        var tools = PhoneSettings.Tools.harmless
        tools.openAtLogin = { _ in throw Refused() }
        let before = m.config
        let reply = await change(phone(m, tools)) { $0.launchAtLogin.toggle(); $0.mute.toggle() }
        XCTAssertNotNil(reply.problem)
        XCTAssertEqual(m.config.launchAtLogin, before.launchAtLogin)
        XCTAssertEqual(m.config.muteOnLidClose, !before.muteOnLidClose)
    }

    func testSettingsTravelSealedAndOnlyToThePairedPhone() async throws {
        let m = h.makeManager(), phone = self.phone(m, .harmless), pair = PhonePair.random(), listener = FeedListener()
        listener.handleSettings = { await phone.answer($0) }
        try listener.start(pair: pair, advertise: false)
        defer { listener.stop() }
        for _ in 1...100 where listener.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let seen = try await LiveLink.settings(.init(), pair: pair, over: WifiStream(to: endpoint), seconds: 5)
        var wanted = seen.settings
        wanted.endFloor = 45
        // As long as the lists may get.
        wanted.freezeList = (0..<200).map { "com.example." + String(repeating: "x", count: 60) + "\($0)" }
        let edit = SettingsRequest(edit: .init(old: seen.settings, new: wanted))
        let reply = try await LiveLink.settings(edit, pair: pair, over: WifiStream(to: endpoint), seconds: 5)
        XCTAssertNil(reply.problem)
        XCTAssertEqual(reply.settings, wanted)
        do {
            _ = try await LiveLink.settings(edit, pair: .random(), over: WifiStream(to: endpoint), seconds: 2)
            XCTFail("an unpaired phone read the settings")
        } catch {}

        let challenge = Data(repeating: 1, count: 32), packet = try pair.sealSettings(edit, challenge: challenge)
        XCTAssertNil(packet.range(of: Data("com.example".utf8)))
        XCTAssertEqual(try pair.openSettings(packet, challenge: challenge), edit)
        XCTAssertThrowsError(try pair.openSettings(packet, challenge: Data(repeating: 2, count: 32)))
        XCTAssertThrowsError(try pair.openSettingsReply(packet, challenge: challenge))
        XCTAssertFalse(pair.acceptsControlMarker(pair.settingsMarker(for: challenge), for: challenge))
        XCTAssertFalse(pair.acceptsChatMarker(pair.settingsMarker(for: challenge), for: challenge))
    }

    // MARK: Sleep

    func testSleepFromThePhoneTurnsNoctalOffFirst() async throws {
        let m = h.makeManager(), name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controls = PhoneControls(manager: m, defaults: defaults)
        await m.keepAwakeIndefinitely()
        XCTAssertTrue(m.isActive)
        var slept = 0
        m.sleepMac = { slept += 1 }
        await m.sleepIfOff()
        XCTAssertEqual(slept, 0, "nothing sleeps while Noctal is on")

        let stale = PhoneRequest(control: .sleep, rule: controls.rule)
        await m.keepAwakeIndefinitely()
        do { try await controls.apply(stale); XCTFail("an old request was used") } catch {}
        XCTAssertTrue(m.isActive)
        try await controls.apply(.init(control: .sleep, rule: controls.rule))
        XCTAssertFalse(m.isActive)
        await m.sleepIfOff()
        XCTAssertEqual(slept, 1)
        try await controls.apply(.init(control: .sleep, rule: controls.rule))
        XCTAssertFalse(m.isActive, "it can also sleep when Noctal is already off")
    }

    private func start(_ policy: StopPolicy, on m: SessionManager) async throws {
        let rejection = await m.savePhonePolicy(policy)
        XCTAssertNil(rejection)
        let started = await m.startsWithSavedPhonePolicy()
        XCTAssertTrue(started)
    }
    private func idle(_ now: Date) -> MonitorSnapshot {
        .init(version: 1, captured: now, codex: .init(provider: .codex, windows: [], jobs: [], observed: true),
              claude: .init(provider: .claude, windows: [], jobs: [], observed: true),
              rule: .init(enabled: true, remaining: nil, requiresIdle: false, leaseEnd: nil),
              includesTitles: false, activityMeasured: now, idle: .idle)
    }

    func testARuleCanPutTheMacToSleepWhenItsMet() async throws {
        for sleeps in [true, false] {
            let h = Harness(), m = h.makeManager()
            defer { h.home.destroy() }
            var slept = 0
            m.sleepMac = { [unowned m] in XCTAssertFalse(m.isActive); slept += 1 }
            try await start(.init(idleSeconds: 30, thenSleep: sleeps ? true : nil), on: m)
            for _ in 0..<4 {
                h.clock.advance(10)
                let now = h.clock.now
                await m.pollPhoneRule { _ in self.idle(now) }
            }
            XCTAssertFalse(m.isActive)
            XCTAssertEqual(slept, sleeps ? 1 : 0)
        }
    }

    func testARuleSleepsWhenItsTimeRunsOutButNotAfterWakingUpLate() async throws {
        for (after, naps) in [(1_801.0, 1), (9_000.0, 0)] {
            let h = Harness(), m = h.makeManager()
            defer { h.home.destroy() }
            var slept = 0
            m.sleepMac = { slept += 1 }
            try await start(.init(timing: .duration(minutes: 30), thenSleep: true), on: m)
            h.clock.advance(after)
            await m.deadlinePassed()
            XCTAssertFalse(m.isActive)
            XCTAssertEqual(slept, naps)
        }
        // Turning it off by hand never sleeps, and neither does a lost recovery lease.
        let m = h.makeManager()
        try await start(.init(timing: .duration(minutes: 90), idleSeconds: 30, thenSleep: true), on: m)
        h.clock.advance(301)
        await m.deadlinePassed()
        XCTAssertFalse(m.isActive)
        try await start(.init(timing: .duration(minutes: 90), thenSleep: true), on: m)
        await m.end(reason: .user)
    }

    func testTheOlderCodexRuleKeepsSleepingOnceItsEdited() throws {
        let old = MacRule(enabled: true, remaining: 35, requiresIdle: true, leaseEnd: nil)
        XCTAssertEqual(old.selectedPolicy.thenSleep, true)
        XCTAssertNil(MacRule(enabled: true, remaining: nil, requiresIdle: true, leaseEnd: nil).selectedPolicy.thenSleep)
        let plain = try JSONDecoder().decode(StopPolicy.self, from: Data(#"{"idleSeconds":30}"#.utf8))
        XCTAssertNil(plain.thenSleep)
        XCTAssertTrue(plain.valid)
    }
}
