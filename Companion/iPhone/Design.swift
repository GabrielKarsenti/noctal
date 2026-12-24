import Foundation
import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// One value for daylight, one for night. Follows `colorScheme`, which
    /// the app sets from the Mac's state rather than the phone's setting.
    private init(day: UInt32, night: UInt32) {
        self.init(uiColor: UIColor { traits in UIColor(Color(hex: traits.userInterfaceStyle == .dark ? night : day)) })
    }

    static let ground = Color(day: 0xF8FBFF, night: 0x0A0E1D)
    static let raised = Color(day: 0xE9F0F8, night: 0x181F36)
    static let ink = Color(day: 0x0E1A2E, night: 0xF0F3FB)
    static let mist = Color(day: 0x55647B, night: 0x9CA6C2)
    static let fine = Color(day: 0xD8E2EE, night: 0x232C48)
    static let codexBlue = Color(day: 0x1762CC, night: 0x83C6FA)
    static let claudeOrange = Color(day: 0xC8501F, night: 0xFFA374)
    static let caution = Color(day: 0xA85A00, night: 0xFFC46B)
}

extension AgentName {
    var tint: Color { self == .codex ? .codexBlue : .claudeOrange }
}

extension MacRule {
    /// Whether the Mac is, or was last known to be, kept awake.
    var keepsAwake: Bool { power.map { $0 == .on } ?? enabled }
}

enum Copy {
    static func elapsed(since then: Date, at now: Date) -> String {
        let interval = max(0, Int(now.timeIntervalSince(then)))
        if interval < 60 { return "under 1 min" }
        if interval < 3600 { return "\(interval / 60) min" }
        if interval < 86_400 {
            let minutes = (interval % 3600) / 60
            return minutes == 0 ? "\(interval / 3600) hr" : "\(interval / 3600) hr \(minutes) min"
        }
        let days = interval / 86_400
        return days == 1 ? "1 day" : "\(days) days"
    }
    static func age(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return "Just now" }
        return "\(elapsed(since: date, at: now)) ago"
    }
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
    /// A time on its own when it is today, otherwise with the weekday.
    static func soon(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.wide).hour().minute())
    }
    /// Just the day, or the time when that day is today.
    static func day(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.wide))
    }
    static func minutes(_ count: Int) -> String {
        Duration.seconds(count * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
    }
    /// The shortest way to write a length: "30m", "4h", "1h 30m", "3d".
    static func short(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow))
    }
    static func model(_ name: String) -> String {
        if name.hasPrefix("claude-") {
            let elements = name.dropFirst(7).split(separator: "-")
            if elements.count >= 3, let n = Int(elements[1]), let v = Int(elements[2]), n < 100, v < 100 {
                return "Claude \(elements[0].capitalized) \(n).\(v)"
            }
        }
        if name.hasPrefix("gpt-") { return "GPT-" + name.dropFirst(4) }
        return name
    }

    /// The stop rule as the end of a sentence: "Codex has 65% left or Claude and Codex finish".
    static func conditions(_ rule: MacRule, now: Date) -> String? {
        let policy = rule.selectedPolicy
        var parts: [String] = []
        if let timing = policy.timing {
            if let end = rule.leaseEnd {
                parts.append(soon(end, now: now))
            } else {
                switch timing {
                case .duration(let count): parts.append("\(minutes(count)) has passed")
                case .endTime(let end): parts.append(soon(end, now: now))
                }
            }
        }
        for (agent, limit) in [(AgentName.codex, policy.codex), (.claude, policy.claude)] {
            guard let limit else { continue }
            parts.append(limit.window == 300 ? "\(agent.rawValue)’s 5-hour limit has \(limit.remaining)% left"
                : "\(agent.rawValue) has \(limit.remaining)% left")
        }
        if policy.idleSeconds != nil { parts.append("Claude and Codex finish") }
        return parts.isEmpty ? nil : parts.formatted(.list(type: .or))
    }
}

/// Wraps text into lines of similar length, so no word is left alone.
struct Balanced: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let full = text.sizeThatFits(proposal)
        guard let limit = proposal.width, limit.isFinite, limit > 0 else { return full }
        var low = limit * 0.4, high = limit
        for _ in 0..<7 {
            let middle = (low + high) / 2
            if text.sizeThatFits(.init(width: middle, height: nil)).height > full.height { low = middle } else { high = middle }
        }
        return text.sizeThatFits(.init(width: high, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Color.mist).fixedSize(horizontal: false, vertical: true)
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title3.weight(.semibold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
    }
}

struct Fact: View {
    let label: String
    let detail: String
    var accent = Color.ink
    init(_ name: String, _ value: String, accent: Color = .ink) { label = name; detail = value; self.accent = accent }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(label).foregroundStyle(Color.mist).fixedSize()
                Spacer()
                Text(detail).foregroundStyle(accent).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(label).foregroundStyle(Color.mist)
                Text(detail).foregroundStyle(accent).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.body).monospacedDigit().accessibilityElement(children: .combine)
    }
}

/// The main action on the ground.
struct BigAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Color.ground).background(Color.ink, in: .capsule)
            .opacity(configuration.isPressed ? 0.75 : enabled ? 1 : 0.35)
    }
}

/// The main action in the sky, where the ground's colours don't apply.
struct SkyAction: ButtonStyle {
    var inset: CGFloat = 26
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).padding(.horizontal, inset).frame(minHeight: 50)
            .foregroundStyle(Color(hex: 0x0E1A2E)).background(.white, in: .capsule)
            .opacity(configuration.isPressed ? 0.8 : enabled ? 1 : 0.5)
    }
}

extension View {
    /// Liquid Glass where the system has it, a plain material before that.
    @ViewBuilder func glassCapsule() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.ultraThinMaterial, in: .capsule)
        }
    }
}

/// How much is left, with a notch where the stop rule ends the session.
struct Level: View {
    let remaining: Double?
    let tint: Color
    var stop: Int?
    var height: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            Capsule().fill(Color.fine)
                .overlay(alignment: .leading) {
                    if let remaining, remaining > 0 {
                        Capsule().fill(tint).frame(width: max(height, width * remaining / 100))
                    }
                }
                .overlay(alignment: .leading) {
                    if let stop {
                        Capsule().fill(Color.ink).frame(width: 3, height: height + 8)
                            .padding(2.5).background(Color.ground, in: .capsule)
                            .offset(x: width * CGFloat(stop) / 100 - 4)
                    }
                }
        }
        .frame(height: height).padding(.vertical, 5)
        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: remaining)
        .accessibilityHidden(true)
    }
}

/// What a chat is doing: a turning arc while it works, a symbol otherwise.
struct StateMark: View {
    let state: WorkItem.State
    let live: Bool
    let tint: Color

    var body: some View {
        ZStack {
            if state == .working && live {
                TurningArc(tint: tint)
            } else {
                Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(tint)
                    .frame(width: 26, height: 26).background(tint.opacity(0.14), in: .circle)
            }
        }
        .frame(width: 26, height: 26).accessibilityHidden(true)
    }

    private var symbol: String {
        switch state {
        case .waiting: "hand.raised.fill"
        case .finished: "checkmark"
        case .interrupted: "stop.fill"
        case .working, .unknown: "clock"
        }
    }
}

private struct TurningArc: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { time in
            let seconds = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6)
            Circle().stroke(tint.opacity(0.2), lineWidth: 3)
                .overlay {
                    Circle().trim(from: 0, to: 0.3).stroke(tint, style: .init(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(reduceMotion ? -90 : seconds / 1.6 * 360))
                }
                .padding(2.5)
        }
    }
}
