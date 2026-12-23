import Foundation

/// An active keep-awake session. `endsAt` is the only thing that keeps sleep
/// disabled; everything else is bookkeeping.
struct Session: Codable, Equatable, Sendable {
    /// Indefinite sessions renew a short recovery lease while the app runs.
    var indefinite: Bool? = nil
    var isIndefinite: Bool { indefinite == true }
    var untilAgentsFinish: Bool? = nil
    var waitsForAgents: Bool { untilAgentsFinish == true }
    var codexLimit: Int? = nil
    var stopPolicy: StopPolicy? = nil
    var stopAt: Date? = nil
    var ruleRevision: UUID? = nil
    var renewsLease: Bool {
        if let stopPolicy { return stopPolicy.monitorsAgents || stopPolicy.isIndefinite }
        return isIndefinite || waitsForAgents || codexLimit != nil
    }

    mutating func apply(_ policy: StopPolicy, at now: Date) {
        let previousTiming = stopPolicy?.timing
        if previousTiming != policy.timing {
            stopAt = policy.timing?.deadline(from: now)
        }
        stopPolicy = policy
        codexLimit = nil
        untilAgentsFinish = nil
        indefinite = policy.isIndefinite ? true : nil
        ruleRevision = UUID()
        renew(at: now)
    }

    mutating func renew(at now: Date) {
        let recoveryEnd = now.addingTimeInterval(300)
        endsAt = renewsLease ? min(recoveryEnd, stopAt ?? recoveryEnd) : (stopAt ?? recoveryEnd)
    }
    var startedAt: Date
    var endsAt: Date
    /// Every extension applied, in order, in seconds.
    var extensions: [TimeInterval]

    init(startedAt: Date, endsAt: Date, extensions: [TimeInterval] = []) {
        self.startedAt = startedAt
        self.endsAt = endsAt
        self.extensions = extensions
    }

    /// Seconds left until `endsAt`, never negative.
    func remaining(at now: Date) -> TimeInterval {
        SessionMath.remaining(until: endsAt, at: now)
    }

    /// True once `now` reaches `endsAt`.
    func isExpired(at now: Date) -> Bool {
        SessionMath.isExpired(endsAt: endsAt, at: now)
    }

    /// Shape of the menu bar countdown, derived from the session's span so it
    /// survives a relaunch without another persisted field. Because
    /// `remaining` never exceeds this span, the shape always has room for the
    /// value. An extension widens the span and can promote the shape, which
    /// is a one-off change at a user action, never a per-tick one.
    var countdownShape: CountdownShape {
        CountdownShape(initialDuration: endsAt.timeIntervalSince(startedAt))
    }
}
