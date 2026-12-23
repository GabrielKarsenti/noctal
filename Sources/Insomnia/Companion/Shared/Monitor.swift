import Foundation

enum AgentName: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex = "Codex", claude = "Claude"
    var id: String { rawValue }
}

struct PlanWindow: Codable, Equatable, Sendable, Identifiable {
    enum Source: String, Codable, Sendable {
        case rollout, desktop, statusLine, example, account
        var caption: String {
            switch self {
            case .rollout: "Codex activity log"
            case .desktop: "Claude Desktop"
            case .account: "Claude usage cache"
            case .statusLine: "Claude Code status line"
            case .example: "Sample data"
            }
        }
    }
    let minutes: Int
    let used: Double
    let measured: Date
    let resets: Date?
    let source: Source
    var id: Int { minutes }
    var label: String {
        switch minutes {
        case 10_080: "Weekly"
        case 300: "5-hour"
        case 1_440: "Daily"
        default: minutes.isMultiple(of: 60) ? "\(minutes / 60)-hour" : "\(minutes)-minute"
        }
    }
    var remaining: Double { max(0, 100 - used) }
    var remainingText: String { Self.percent(remaining) }
    static func percent(_ n: Double) -> String {
        if n > 0 && n < 1 { return "<1%" }
        if n > 99 && n < 100 { return ">99%" }
        return "\(Int(n.rounded()))%"
    }
    func isValid(at now: Date) -> Bool {
        minutes > 0 && minutes <= 44_640 && (0...100).contains(used)
            && measured <= now.addingTimeInterval(120)
            && (resets ?? measured.addingTimeInterval(Double(minutes) * 60)) > now
    }
    func isOld(at now: Date) -> Bool { now.timeIntervalSince(measured) > 15 * 60 }
    var supportsAutomation: Bool { resets != nil && (source == .rollout || source == .statusLine) }
    func isActionable(at now: Date) -> Bool {
        supportsAutomation && measured <= now && isValid(at: now) && !isOld(at: now)
    }

    static func label(for minutes: Int) -> String {
        minutes == 300 ? "5-hour" : "Weekly"
    }
}

struct WorkItem: Codable, Equatable, Sendable, Identifiable {
    enum State: String, Codable, Sendable {
        case working, waiting, finished, interrupted, unknown
        var active: Bool { self == .working || self == .waiting }
        var label: String {
            switch self {
            case .working: "Working"
            case .waiting: "Waiting for input"
            case .finished: "Finished"
            case .interrupted: "Stopped"
            case .unknown: "Unconfirmed"
            }
        }
    }
    let id: String
    let provider: AgentName
    let title: String
    let state: State
    let updated: Date
    let started: Date?
    let model: String?
    let tokens: Int?
    let partial: Bool
}

struct AgentReport: Codable, Equatable, Sendable {
    let provider: AgentName
    var windows: [PlanWindow]
    let jobs: [WorkItem]
    let observed: Bool
    func weekly(at now: Date) -> PlanWindow? {
        windows.first { $0.minutes == 10_080 && $0.isValid(at: now) }
    }
}

/// Each selected condition can end the session on its own. No conditions means
/// indefinite. A duration starts when applied, while a date is absolute.
struct StopPolicy: Codable, Equatable, Sendable {
    enum Timing: Codable, Equatable, Sendable {
        case duration(minutes: Int)
        case endTime(Date)

        func deadline(from now: Date) -> Date {
            switch self {
            case .duration(let minutes): now.addingTimeInterval(Double(minutes) * 60)
            case .endTime(let end): end
            }
        }
    }

    struct Threshold: Codable, Equatable, Sendable {
        var remaining: Int
        var window: Int
        var valid: Bool { (0...99).contains(remaining) && [300, 10_080].contains(window) }
        var label: String { "\(PlanWindow.label(for: window)) · \(remaining)% remaining or less" }

        func reached(in report: AgentReport?, at now: Date) -> Bool {
            report?.windows.contains {
                $0.minutes == window && $0.isActionable(at: now) && $0.remaining <= Double(remaining)
            } == true
        }
    }

    var timing: Timing? = nil
    var codex: Threshold? = nil
    var claude: Threshold? = nil
    var idleSeconds: Int? = nil

    var monitorsAgents: Bool { codex != nil || claude != nil || idleSeconds != nil }
    var isIndefinite: Bool { timing == nil && !monitorsAgents }
    var valid: Bool {
        guard codex?.valid != false, claude?.valid != false,
              (10...3600).contains(idleSeconds ?? 30) else { return false }
        switch timing {
        case .duration(let minutes): return (1...43_200).contains(minutes)
        case .endTime(let date): return date.timeIntervalSince1970.isFinite
        case nil: return true
        }
    }
}

struct MacRule: Codable, Equatable, Sendable {
    let enabled: Bool
    let remaining: Int?
    let requiresIdle: Bool
    let leaseEnd: Date?
    var policy: StopPolicy? = nil
    var started: Date? = nil
    var revision: UUID? = nil
    var maxDurationMinutes: Int? = nil
    var power: Power? = nil

    enum Power: String, Codable, Sendable {
        case on, off, restoring
    }

    var selectedPolicy: StopPolicy {
        if let policy { return policy }
        var selection = StopPolicy()
        if let remaining { selection.codex = .init(remaining: remaining, window: 10_080) }
        if requiresIdle { selection.idleSeconds = 30 }
        if let leaseEnd { selection.timing = .endTime(leaseEnd) }
        return selection
    }

    var status: String {
        switch power {
        case .on: "Noctal is on"
        case .off: "Noctal is off"
        case .restoring: "Mac power change in progress"
        case nil: enabled ? "Noctal was on" : "Noctal was off"
        }
    }

    var description: String {
        if !enabled { return "Noctal is off" }
        if let policy {
            if policy.isIndefinite { return "Keep awake indefinitely" }
            var choices: [String] = []
            if policy.timing != nil { choices.append("Time limit") }
            if policy.codex != nil { choices.append("Codex limit") }
            if policy.claude != nil { choices.append("Claude limit") }
            if policy.idleSeconds != nil { choices.append("Both agents idle") }
            return choices.joined(separator: " or ")
        }
        if let remaining {
            return requiresIdle ? "\(remaining)% Codex left or both apps idle" : "\(remaining)% Codex left"
        }
        if requiresIdle { return "Until both apps finish" }
        if leaseEnd != nil { return "Timed session" }
        return "Keep awake indefinitely"
    }
}

/// The only wire format. Never include raw events, paths, prompts, organization IDs,
/// provider credentials, the Mac's login name or internal session identifiers.
struct MonitorSnapshot: Codable, Equatable, Sendable {
    let version: Int
    var captured: Date
    var codex: AgentReport
    var claude: AgentReport
    var rule: MacRule
    let includesTitles: Bool
    var activityMeasured: Date? = nil
    var idle: IdleObservation? = nil
    var rejection: ControlRejection? = nil

    enum IdleObservation: String, Codable, Sendable {
        case idle, busy, unavailable
    }

    enum ControlRejection: String, Codable, Sendable, Error {
        case changed, invalid, failed
        var message: String {
            switch self {
            case .changed: "The Mac changed since your last update. Review the current state and try again."
            case .invalid: "The Mac rejected this rule. Check the duration or choose a future end time."
            case .failed: "The Mac couldn’t complete the change. Check its current power state and try again."
            }
        }
    }

    func report(_ agent: AgentName) -> AgentReport { agent == .codex ? codex : claude }
    var allJobs: [WorkItem] {
        (codex.jobs + claude.jobs).sorted {
            if $0.state.active != $1.state.active { return $0.state.active }
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            return $0.id < $1.id
        }
    }
    var running: [WorkItem] { allJobs.filter { $0.state.active } }
    var completeObservation: Bool { codex.observed && claude.observed && !allJobs.contains { $0.state == .unknown } }
    func isCurrent(at date: Date) -> Bool { (-120...45).contains(date.timeIntervalSince(captured)) }
    func checked(at now: Date) throws -> Self {
        guard version == 1, captured <= now.addingTimeInterval(120), captured.timeIntervalSince1970 > 0,
              codex.provider == .codex, claude.provider == .claude, (0...99).contains(rule.remaining ?? 0),
              rule.policy?.valid != false, Set(allJobs.map(\.id)).count == allJobs.count else { throw LinkError.badRecord }
        for source in [codex, claude] {
            guard source.jobs.count <= 128, source.windows.count <= 6,
                  Set(source.windows.map(\.minutes)).count == source.windows.count,
                  source.windows.allSatisfy({ $0.isValid(at: captured) }),
                  source.jobs.allSatisfy({ $0.provider == source.provider && !$0.id.isEmpty &&
                      !$0.title.isEmpty && $0.title.utf8.count < 1_024 && $0.id.utf8.count <= 80 &&
                      ($0.tokens ?? 0) >= 0 && $0.updated <= captured.addingTimeInterval(120) &&
                      ($0.model?.count ?? 0) <= 100 }) else { throw LinkError.badRecord }
        }
        return self
    }
}

enum LinkError: Error, LocalizedError {
    case badCode, badRecord, expired, storage, unavailable, deadline, cannotOpen, wrongMac, tooLarge
    var errorDescription: String? {
        switch self {
        case .badCode: "This isn’t a Noctal pairing code. Open iPhone in the Mac menu to get one."
        case .badRecord: "This update couldn’t be verified. Refresh or pair with the Mac again."
        case .expired: "The Mac sent an older update. The last verified reading is still here."
        case .storage: "Noctal couldn’t save the pairing securely. Unlock the device and try again."
        case .unavailable: "Can’t reach your Mac. Check that Noctal is sharing on the same Wi-Fi."
        case .deadline: "Your Mac didn’t respond. Check Wi-Fi and Local Network access."
        case .cannotOpen: "Choose the same Insomnia folder you selected on your Mac. Let Files finish downloading."
        case .wrongMac: "The file belongs to a different pairing. Enter the current private code on your Mac."
        case .tooLarge: "This file is too large to be a Noctal update."
        }
    }
}
