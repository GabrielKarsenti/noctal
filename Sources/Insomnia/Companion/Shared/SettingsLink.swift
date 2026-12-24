import Foundation

/// Every Noctal setting on the Mac that its paired phone can see and change.
struct MacSettings: Codable, Equatable, Sendable {
    var keepDisplayAwake: Bool
    /// Timer lengths in seconds.
    var presets: [Int]
    var defaultPreset: Int

    // While the lid is closed. Apps are listed by bundle identifier.
    var darkenDisplay: Bool
    var lowPowerLidClosed: Bool
    var mute: Bool
    var pauseDocker: Bool
    var freezeOthers: Bool
    var freezeList: [String]
    var agentList: [String]

    var lowPowerFloor: Int
    var endFloor: Int
    var thermalRules: Bool

    var hotspotName: String
    var nudgeSeconds: Int
    var tmuxTargets: [String]

    var launchAtLogin: Bool
    var includeTitles: Bool
    var reachAway: Bool

    /// Stands in until the Mac has sent its own.
    static let unread = MacSettings(keepDisplayAwake: false, presets: [], defaultPreset: 0, darkenDisplay: false, lowPowerLidClosed: false,
                                    mute: false, pauseDocker: false, freezeOthers: false, freezeList: [], agentList: [], lowPowerFloor: 0,
                                    endFloor: 0, thermalRules: false, hotspotName: "", nudgeSeconds: 0, tmuxTargets: [],
                                    launchAtLogin: false, includeTitles: false, reachAway: false)

    /// Makes the changes between two versions here, and leaves alone
    /// everything else, which someone may have changed in the meantime.
    mutating func apply(from old: Self, to new: Self) {
        func take<Value: Equatable>(_ key: WritableKeyPath<Self, Value>) {
            if old[keyPath: key] != new[keyPath: key] { self[keyPath: key] = new[keyPath: key] }
        }
        func merge<Item: Equatable>(_ key: WritableKeyPath<Self, [Item]>) {
            let before = old[keyPath: key], after = new[keyPath: key]
            self[keyPath: key].removeAll { before.contains($0) && !after.contains($0) }
            for item in after where !before.contains(item) && !self[keyPath: key].contains(item) { self[keyPath: key].append(item) }
        }
        take(\.keepDisplayAwake)
        if old.presets != new.presets {
            merge(\.presets)
            presets.sort()
        }
        take(\.defaultPreset)
        take(\.darkenDisplay)
        take(\.lowPowerLidClosed)
        take(\.mute)
        take(\.pauseDocker)
        take(\.freezeOthers)
        merge(\.freezeList)
        merge(\.agentList)
        take(\.lowPowerFloor)
        take(\.endFloor)
        take(\.thermalRules)
        take(\.hotspotName)
        take(\.nudgeSeconds)
        merge(\.tmuxTargets)
        take(\.launchAtLogin)
        take(\.includeTitles)
        take(\.reachAway)
    }

    /// Why the Mac can't take these. Only looks at what differs from `old`,
    /// so a value typed on the Mac never blocks an unrelated change.
    func problem(replacing old: Self, longest: Int) -> String? {
        let apps = (freezeList + agentList).filter { !(old.freezeList + old.agentList).contains($0) }
        if !apps.allSatisfy(Self.isAppIdentifier) { return "An app identifier looks like com.example.app." }
        let lengths = presets.filter { !old.presets.contains($0) } + (defaultPreset == old.defaultPreset ? [] : [defaultPreset])
        if !lengths.allSatisfy((60...max(60, longest)).contains) { return "That timer is too short or too long for your Mac." }
        let panes = tmuxTargets.filter { !old.tmuxTargets.contains($0) }
        if !panes.allSatisfy({ Self.isPlain($0, upTo: 100) }) { return "Enter a tmux target such as work:1.0." }
        if hotspotName != old.hotspotName, !hotspotName.isEmpty, !Self.isPlain(hotspotName, upTo: 32) {
            return "A hotspot name can be up to 32 characters."
        }
        if max(freezeList.count, agentList.count, presets.count, tmuxTargets.count) > 200 { return "That list is full." }
        guard (0...100).contains(lowPowerFloor), (0...100).contains(endFloor),
              nudgeSeconds == old.nudgeSeconds || (10...900).contains(nudgeSeconds) else { return "That number is out of range." }
        return nil
    }
    static func isAppIdentifier(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\-]{0,199}/) != nil }
    private static func isPlain(_ text: String, upTo limit: Int) -> Bool {
        !text.allSatisfy(\.isWhitespace) && text.utf8.count <= limit
            && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

struct SettingsRequest: Codable, Equatable, Sendable {
    /// Names both versions, so the Mac can tell what the person changed.
    /// Making the same edit twice does nothing the second time.
    struct Edit: Codable, Equatable, Sendable {
        let old: MacSettings
        let new: MacSettings
        /// Goes into the Mac's Keychain and is never sent back.
        var hotspotPassword: String? = nil
    }
    /// Missing when the phone only wants to look.
    var edit: Edit? = nil

    static let maxPacket = 96 * 1024
}

struct SettingsReply: Codable, Equatable, Sendable {
    struct App: Codable, Hashable, Identifiable, Sendable {
        let id: String
        let name: String
    }
    /// What the Mac has now, whether or not it took the edit.
    var settings: MacSettings
    /// Names for the apps on either list.
    var listed: [App]
    /// Apps open now that could go on a list.
    var running: [App]
    /// Names of the apps "freeze every other app" would add right now.
    var wouldFreeze: [String]
    /// The longest timer the Mac accepts, in seconds.
    var longest: Int
    var problem: String? = nil

    static let maxPacket = 96 * 1024
}

// Older Macs close the connection on this marker, so the phone only uses it
// when the Mac's report says it offers settings.
extension PhonePair {
    func settingsMarker(for challenge: Data) -> Data { marker("phone-settings-frame", for: challenge) }
    func acceptsSettingsMarker(_ marker: Data, for challenge: Data) -> Bool { accepts(marker, as: "phone-settings-frame", for: challenge) }

    func sealSettings(_ request: SettingsRequest, challenge: Data) throws -> Data {
        try seal(request, as: "settings-request-v1", challenge: challenge, limit: SettingsRequest.maxPacket)
    }
    func openSettings(_ packet: Data, challenge: Data) throws -> SettingsRequest {
        try open(packet, as: "settings-request-v1", challenge: challenge)
    }
    func sealSettings(_ reply: SettingsReply, challenge: Data) throws -> Data {
        try seal(reply, as: "settings-reply-v1", challenge: challenge, limit: SettingsReply.maxPacket)
    }
    func openSettingsReply(_ packet: Data, challenge: Data) throws -> SettingsReply {
        try open(packet, as: "settings-reply-v1", challenge: challenge)
    }
}
