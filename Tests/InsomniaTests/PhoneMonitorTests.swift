import XCTest
import AppKit
import SwiftUI
import CoreImage
import Foundation
@preconcurrency import Network
@testable import Insomnia

@MainActor
final class PhoneMonitorTests: XCTestCase {
    let rule = MacRule(enabled: true, remaining: 65, requiresIdle: true, leaseEnd: nil)

    func example(now: Date = Date()) -> MonitorSnapshot {
        let work = WorkItem(id: "123", provider: .codex, title: "Launch test", state: .working,
                            updated: now, started: now, model: nil, tokens: 234, partial: false)
        return MonitorSnapshot(version: 1, captured: now,
            codex: .init(provider: .codex, windows: [], jobs: [work], observed: true),
            claude: .init(provider: .claude, windows: [], jobs: [], observed: true), rule: rule, includesTitles: true)
    }

    func testDecodingAndPrivacy() async throws {
        let h = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: h) }
        let now = Date(timeIntervalSince1970: 1_799_999_999)
        let t = Int(now.timeIntervalSince1970)
        func put(_ path: String, _ data: String) throws -> URL {
            let file = h.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            return file
        }
        let session = "55daff98-9999-41f1-9c18-b2662f4a224d"
        let rollout = try put(".codex/sessions/rollout-\(session).jsonl", """
        {"type":"event_msg","payload":{"type":"task_started"},"timestamp":\(t-15)}
        {"type":"response_item","payload":{"text":"SECRET_TEXT"},"timestamp":\(t-10)}
        {"type":"event_msg","timestamp":\(t),"payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":87}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":35,"window_minutes":10080,"resets_at":\(t+9000)},"secondary":{"used_percent":18,"window_minutes":300,"resets_at":\(t+3000)}}}}
        """)
        _ = try put(".codex/session_index.jsonl","{\"id\":\"\(session)\",\"thread_name\":\"Check camera\"}")
        _ = try put(".claude/sessions/142.json", """
        {"pid":142,"status":"busy","sessionId":"\(session)","updatedAt":\(t*1000),"name":"Edit slides","cwd":"/Users/SECRET_USERNAME"}
        """)
        let message = #"{"type":"assistant","message":{"id":"a1","model":"claude-opus-5-6","content":"SECRET_TEXT","usage":{"input_tokens":1,"output_tokens":22,"cache_creation_input_tokens":14,"cache_read_input_tokens":7}}}"#
        _ = try put(".claude/projects/mac/\(session).jsonl", [message,message].joined(separator: "\n"))
        _ = try put("Library/Application Support/Claude/plan-usage-history.json","""
        {"samples":[{"org":"SECRET_ORG","u":{"sd":29,"fh":80},"t":\(t*1000)}]}
        """)
        let monitor = MacMonitor(home: h)
        let reading = await monitor.read(rule: rule, includeTitles: true, logs: [rollout], now: now) { $0 == 142 }
        XCTAssertEqual(reading.running.count,2)
        XCTAssertEqual(reading.codex.weekly(at: now)?.remaining,65)
        XCTAssertEqual(reading.codex.jobs.first?.title,"Check camera")
        XCTAssertEqual(reading.codex.jobs.first?.tokens,87)
        XCTAssertEqual(reading.claude.jobs.first?.tokens,44)
        XCTAssertEqual(reading.claude.weekly(at: now)?.remaining,71)
        XCTAssertEqual(reading.claude.jobs.first?.title,"Edit slides")
        XCTAssertFalse(reading.isCurrent(at: now.addingTimeInterval(46)))
        XCTAssertNil(reading.codex.weekly(at: now.addingTimeInterval(10_000)))
        let payload = String(decoding: try JSONEncoder().encode(reading.checked(at: now)), as: UTF8.self)
        for text in ["SECRET",session,"/Users/", "sessionId", "cwd"] { XCTAssertFalse(payload.contains(text)) }
        let hidden = await monitor.read(rule: rule, includeTitles: false, logs: [], now: now) { _ in false }
        let safe = String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self)
        XCTAssertFalse(safe.contains("Check camera"))
        XCTAssertFalse(safe.contains("Edit slides"))
        XCTAssertEqual(hidden.running.count,0)
        XCTAssertEqual(LocalMetrics.title("key sk-foobar",agent: .codex,id: "12345",show: true),"Codex chat 1234")
        let missing = await monitor.read(rule: rule, includeTitles: true, logs: nil, now: now) { _ in false }
        XCTAssertFalse(missing.completeObservation)
        _ = try put("Library/Application Support/Insomnia/ClaudeUsage.json","""
        {"measured":\(t),"rate_limits":{"seven_day":{"used_percentage":63,"resets_at":\(t+250)},"five_hour":{"used_percentage":17,"resets_at":\(t+180)}}}
        """)
        let official = await monitor.read(rule: rule, includeTitles: false, logs: [], now: now) { _ in false }
        XCTAssertEqual(official.claude.weekly(at: now)?.remaining,37)
        XCTAssertEqual(official.claude.weekly(at: now)?.source, .statusLine)
        let expired = await monitor.read(rule: rule, includeTitles: false, logs: [], now: now.addingTimeInterval(300)) { _ in false }
        XCTAssertNil(expired.claude.weekly(at: now.addingTimeInterval(300)))
    }

    func testEncryptedFileRoundtrip() throws {
        let a = PhonePair.random(), b = PhonePair.random()
        let other = try PhonePair(code: a.code)
        XCTAssertThrowsError(try PhonePair(code: "https://example.com"))
        XCTAssertEqual(a.serviceName,other.serviceName)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let report = example()
        let blob = try a.seal(report)
        XCTAssertNil(blob.range(of: Data("Launch test".utf8)))
        try SnapshotFolder.write(blob, in: file)
        let data = try SnapshotFolder.read(in: file)
        XCTAssertEqual(try other.open(data),report)
        XCTAssertThrowsError(try b.open(data))
        XCTAssertThrowsError(try a.open(data.dropLast()))
        XCTAssertThrowsError(try a.open(Data(count: PhonePair.maxSize + 1)))
        XCTAssertThrowsError(try a.open(data,challenge: Data(repeating: 1,count: 32)))
    }

    func testLocalNetworkRoundtrip() async throws {
        let a = PhonePair.random(), bridge = FeedListener(), reading = example()
        try bridge.start(pair: a, advertise: false)
        defer { bridge.stop() }
        bridge.snapshot = reading
        for _ in 1...100 where bridge.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(bridge.port)
        let address = NWEndpoint.hostPort(host: "127.0.0.1",port: port)
        let result = try await LiveLink.receive(pair: a, from: address)
        XCTAssertEqual(result,reading)
        do {
            _ = try await LiveLink.receive(pair: PhonePair.random(), from: address)
            XCTFail("Unpaired clients must not receive a snapshot")
        } catch {}
        let again = try await LiveLink.receive(pair: a, from: address)
        XCTAssertEqual(again,reading)
    }

    func testPairingAndActiveDropdownLayout() async throws {
        _ = NSApplication.shared
        let harness = Harness()
        defer { harness.home.destroy() }
        let manager = harness.makeManager()
        func menuSize() -> NSSize {
            NSHostingView(rootView: SessionDropdownView(manager:manager,showSettings:{})).fittingSize
        }
        let idle = menuSize()
        XCTAssertEqual(idle.width,310,accuracy:1)
        // The menu and the iPhone share one rule.
        let rule = StopPolicy(timing: .duration(minutes: 120), codex: .init(remaining: 30, window: 10_080),
                              idleSeconds: 30, thenSleep: true)
        let rejection = await manager.savePhonePolicy(rule)
        XCTAssertNil(rejection)
        let started = await manager.startsWithSavedPhonePolicy()
        XCTAssertTrue(started)
        XCTAssertEqual(manager.remainingText, "On until Claude and Codex finish, Codex has 30% left, or time runs out, then sleep")
        let enabled = menuSize()
        XCTAssertGreaterThan(enabled.height, idle.height, "active details expand in the dropdown")
        XCTAssertEqual(enabled.width, idle.width)
        defer { XCTAssertFalse(MacLink.shared.showCode) }
        func inspect<V:View>(_ view: V, width: CGFloat, name: String) throws {
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            XCTAssertEqual(size.width,width,accuracy:1)
            XCTAssertGreaterThan(size.height,220)
            XCTAssertLessThan(size.height,725)
            print("Measured", name, Int(size.width), Int(size.height))
            if let path = ProcessInfo.processInfo.environment["INSOMNIA_TEST_ARTIFACTS"] {
                // Only the unpaired panel and simulated active menu are captured.
                let canvas = NSHostingView(rootView:view.padding(10).background(Color(nsColor:.windowBackgroundColor)))
                let window = NSWindow(contentRect:NSRect(origin:.zero,size:canvas.fittingSize),styleMask:[.borderless],backing:.buffered,defer:false)
                window.isReleasedWhenClosed = false
                window.contentView = canvas
                canvas.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in:canvas.bounds))
                canvas.cacheDisplay(in:canvas.bounds,to:bitmap)
                let png = try XCTUnwrap(bitmap.representation(using:.png,properties:[:]))
                window.close()
                try png.write(to:URL(fileURLWithPath:path).appending(path:name + ".png"))
            }
        }
        try inspect(SessionDropdownView(manager:manager,showSettings:{}),width:310,name:"dropdown")
        try inspect(SettingsView(manager:manager).frame(height:700),width:480,name:"settings")
        let unpaired = MacLink()
        XCTAssertNil(unpaired.pair)
        try inspect(MacLinkView(link:unpaired),width:532,name:"pairing")
        await manager.end(reason:.user)
        let cleared = await manager.savePhonePolicy(StopPolicy())
        XCTAssertNil(cleared)
        try inspect(SessionDropdownView(manager:manager,showSettings:{}),width:310,name:"dropdown-off")
    }

    func testTrustedPhonesOnlyListsReachableIPhones() throws {
        func device(_ name: String, type: String = "iPhone", reality: String = "physical",
                    pairing: String = "paired", tunnel: String = "connected") -> String {
            """
            {"identifier":"\(UUID().uuidString)","deviceProperties":{"name":"\(name)"},
             "hardwareProperties":{"platform":"iOS","reality":"\(reality)","deviceType":"\(type)"},
             "connectionProperties":{"pairingState":"\(pairing)","tunnelState":"\(tunnel)"}}
            """
        }
        let list = [device("Mine"), device("Nearby", tunnel: "disconnected"), device("Away", tunnel: "unavailable"),
                    device("Tablet", type: "iPad"), device("Simulator", reality: "simulated"),
                    device("Stranger", pairing: "unpaired"), #"{"identifier":"not-a-device"}"#].joined(separator: ",")
        let phones = try PhoneHandoff.phones(in: Data(#"{"result":{"devices":[\#(list)]}}"#.utf8))
        XCTAssertEqual(phones.map(\.name), ["Mine", "Nearby"])
        XCTAssertThrowsError(try PhoneHandoff.phones(in: Data("{}".utf8)))
    }

    func testPastedCode() throws {
        let pair = PhonePair.random()
        XCTAssertEqual(try PhonePair(code: pair.code + "\n").identifier, pair.identifier)
        XCTAssertThrowsError(try PhonePair(code: pair.shortID))
    }

    func testOptionalLiveSimulator() async throws {
        guard let path = ProcessInfo.processInfo.environment["INSOMNIA_SIM_CHECK_DIR"] else {
            throw XCTSkip("Run Companion/Tools/TestSimulator.zsh to exercise the iOS client.")
        }
        let directory = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard directory.path.contains("/Library/Developer/CoreSimulator/Devices/"),
              directory.path.contains("/data/Containers/Data/Application/"),
              directory.lastPathComponent == "Documents" else {
            return XCTFail("A disposable simulator app data directory is required.")
        }
        let keyFile = directory.appending(path: "temporary-test.json")
        let resultFile = directory.appending(path: "transport-ok.txt")
        guard ![keyFile,resultFile].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return XCTFail("Please remove the previous simulator test artifacts first.")
        }
        let pair = PhonePair.random(), listener = FeedListener()
        try listener.start(pair: pair, advertise: false)
        defer {
            listener.stop()
            try? FileManager.default.removeItem(at: keyFile)
            try? FileManager.default.removeItem(at: resultFile)
        }
        let report = await MacMonitor().read(rule: rule, includeTitles: false)
        XCTAssertFalse(report.includesTitles)
        _ = try report.checked(at: Date())
        listener.snapshot = report
        listener.handle = { _ in report }
        for _ in 1...100 where listener.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(listener.port)
        let bytes = try JSONEncoder().encode(["key":pair.code, "port":String(port.rawValue)])
        let scratch = directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard FileManager.default.createFile(atPath: scratch.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
            return XCTFail("Unable to create disposable test key.")
        }
        try FileManager.default.moveItem(at: scratch, to: keyFile)
        let expected = "verified \(report.codex.jobs.count) \(report.claude.jobs.count) \(report.running.count)"
        for _ in 1...250 {
            if let proof = try? String(contentsOf: resultFile, encoding: .utf8) {
                XCTAssertEqual(proof, expected)
                XCTAssertFalse(FileManager.default.fileExists(atPath: keyFile.path))
                print("iPhone simulator received and verified the Mac report. Totals for Codex, Claude and active chats:", expected)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The paired simulator did not acknowledge the report.")
    }

    func testOptionalSimulatorControls() async throws {
        guard let path = ProcessInfo.processInfo.environment["INSOMNIA_SIM_CHECK_DIR"] else {
            throw XCTSkip("Run Companion/Tools/TestSimulator.zsh with the controls option.")
        }
        guard ProcessInfo.processInfo.environment["INSOMNIA_SIM_CONTROLS"] == "1" else {
            throw XCTSkip("Run Companion/Tools/TestSimulator.zsh with the controls option.")
        }
        let directory = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard directory.path.contains("/Library/Developer/CoreSimulator/Devices/"),
              directory.path.contains("/data/Containers/Data/Application/"),
              directory.lastPathComponent == "Documents" else { return XCTFail("A disposable simulator is required.") }

        let h = Harness()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let m = h.makeManager()
        let controls = PhoneControls(manager: m, defaults: defaults)
        let pair = PhonePair.random()
        let listener = FeedListener()
        let key = directory.appending(path: "temporary-test.json")
        let output = directory.appending(path: "controls-ok.txt")
        let passiveOutput = directory.appending(path: "transport-ok.txt")
        defer {
            h.home.destroy()
            defaults.removePersistentDomain(forName: suite)
            listener.stop()
            for file in [key, output, passiveOutput] { try? FileManager.default.removeItem(at: file) }
        }
        var unavailableUntil = Date.distantPast
        var count = 0
        // The relay run goes through the real relay, with a throwaway pairing.
        let away = ProcessInfo.processInfo.environment["INSOMNIA_SIM_RELAY"] == "1"
        var tools = PhoneChats.Tools()
        tools.chat = { .example($0) }
        tools.live = { [:] }
        tools.unavailable = { nil }
        tools.summarize = { detail, _ in .init(happened: "Tested the relay.", now: "", next: "", made: Date(), messages: detail.chat.messages) }
        let chats = PhoneChats(tools: tools, shelf: ChatSummaries(file: h.home.root.appending(path: "summaries.json")))
        listener.handleChat = { chats.answer($0, id: "real") }
        let settings = PhoneSettings(manager: m, sharing: { .init(titles: false, away: true) }, share: { _ in }, tools: .harmless)
        listener.handleSettings = { await settings.answer($0) }
        var slept = 0
        m.sleepMac = { slept += 1 }
        let relay = away ? RelayClient(pair: pair, side: .mac) : nil
        defer { if let relay { Task { await relay.end() } } }
        listener.handle = { request in
            let now = Date()
            guard now >= unavailableUntil else { throw LinkError.unavailable }
            count += 1
            var rejected: MonitorSnapshot.ControlRejection?
            do { try await controls.apply(request) }
            catch { rejected = error as? MonitorSnapshot.ControlRejection ?? .failed }
            if request.action == .sleep && rejected == nil { await m.sleepIfOff() }
            if request.action == .turnOn && rejected == nil { unavailableUntil = now.addingTimeInterval(2) }
            return MonitorSnapshot(version: 1, captured: now,
                codex: .init(provider: .codex, windows: [.init(minutes: 10_080, used: 8, measured: now,
                                                             resets: now.addingTimeInterval(3600), source: .rollout)],
                             jobs: away ? [.init(id: "tag", provider: .codex, title: "Test", state: .finished, updated: now, started: nil,
                                                 model: nil, tokens: nil, partial: false)] : [], observed: true),
                claude: .init(provider: .claude, windows: [.init(minutes: 300, used: 12, measured: now,
                                                                resets: now.addingTimeInterval(3600), source: .statusLine)],
                              jobs: [], observed: true),
                rule: controls.rule, includesTitles: false, activityMeasured: now, idle: .busy, rejection: rejected,
                offers: .init(summaries: away, settings: true))
        }
        try listener.start(pair: pair, advertise: false)
        if let relay {
            Task { await relay.host(status: { _ in }, accept: { stream in Task { @MainActor in listener.accept(stream) } }) }
            try await Task.sleep(for: .seconds(2))
        }
        for _ in 1...100 where listener.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(listener.port)
        XCTAssertFalse(FileManager.default.fileExists(atPath: key.path))
        var record = ["key":pair.code, "port":String(port.rawValue)]
        if away { record["relay"] = "1" }
        let data = try JSONEncoder().encode(record)
        let scratch = directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard FileManager.default.createFile(atPath: scratch.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { return XCTFail("Could not write disposable pairing.") }
        try FileManager.default.moveItem(at: scratch, to: key)
        for _ in 0..<(away ? 900 : 400) {
            if let message = try? String(contentsOf: output, encoding: .utf8) {
                XCTAssertTrue(message.hasPrefix("verified"), message)
                XCTAssertGreaterThanOrEqual(count, 7)
                XCTAssertFalse(h.guardFake.sleepDisabled)
                XCTAssertEqual(m.savedPhonePolicy?.idleSeconds, 45)
                XCTAssertEqual(try h.store.loadConfig()?.endFloor, 25)
                XCTAssertEqual(slept, 1)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("iPhone simulator did not complete the paired control test.")
    }

    func testLocalReportWithNoPrivateOutput() async throws {
        guard ProcessInfo.processInfo.environment["INSOMNIA_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Set INSOMNIA_LIVE_CHECK=1 on a development Mac.")
        }
        let collector = MacMonitor()
        for titles in [true,false] {
            let start = Date()
            let snapshot = await collector.read(rule: rule, includeTitles: titles)
            _ = try snapshot.checked(at: Date())
            print("Local snapshot in \(Int(Date().timeIntervalSince(start)*1000))ms. Complete:", snapshot.completeObservation)
            for group in [snapshot.codex,snapshot.claude] {
                print(group.provider.rawValue, "jobs",group.jobs.count, "active",group.jobs.filter{$0.state.active}.count,
                      "windows", group.windows.map(\.minutes),"token readings",group.jobs.compactMap(\.tokens).count,
                      "named",group.jobs.filter{!$0.title.contains(" chat ")}.count)
                if !titles { XCTAssertTrue(group.jobs.allSatisfy{$0.title.contains(" chat ")}) }
            }
        }
    }
}
