import Cocoa

final class UsageSummary: Decodable {
    struct Allowance: Decodable {
        let label: String
        let used: Double
        let remaining: Double
        let resetsAt: TimeInterval?
        let estTokensLeft: Double?
        let estChatsLeft: Double?
    }

    struct Rolling: Decodable {
        let fiveHour: Double?
        let week: Double?
    }

    struct Day: Decodable {
        struct Report: Decodable {
            let startDate: String
            let tokens: Double
        }

        let localTokens: Double?
        let responses: Int
        let activeChats: Int
        let accountTokens: Double?
        let lastReported: Report?
    }

    let day: String
    let plan: String?
    let generatedAt: TimeInterval
    let accountStale: Bool
    let allowances: [Allowance]
    let today: Day
    let rolling: Rolling?
    let claude: UsageSummary?
}

@MainActor enum UsageMenuContent {
    private static let eastern = TimeZone(identifier: "America/New_York") ?? .current

    static func makeView(summary: UsageSummary?, refreshing: Bool) -> NSView {
        let width: CGFloat = 320
        let contentWidth: CGFloat = 292
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6

        stack.addArrangedSubview(label("Noctal", size: 14, weight: .semibold))
        guard let summary else {
            stack.addArrangedSubview(label(refreshing ? "Reading usage…" : "Usage unavailable. Choose Refresh Usage to retry.",
                                           size: 11, color: .secondaryLabelColor))
            return padded(stack, width: width)
        }
        stack.setCustomSpacing(10, after: stack.arrangedSubviews[0])

        section(into: stack, title: "ChatGPT · Codex", summary: summary, isClaude: false, width: contentWidth)
        divider(into: stack, width: contentWidth)
        if let claude = summary.claude {
            section(into: stack, title: "Claude", summary: claude, isClaude: true, width: contentWidth)
        } else {
            stack.addArrangedSubview(label("Claude", size: 12, weight: .semibold))
            stack.addArrangedSubview(label("Claude usage unavailable", size: 11, color: .secondaryLabelColor))
        }
        divider(into: stack, width: contentWidth)

        let updated = Date(timeIntervalSince1970: summary.generatedAt / 1000)
        let freshness = refreshing ? "Refreshing…" : "Updated \(formatted(updated, as: "h:mm a")) ET · “≈ left” values are estimates"
        stack.addArrangedSubview(label(freshness, size: 10, color: .tertiaryLabelColor))
        return padded(stack, width: width)
    }

    private static func divider(into stack: NSStackView, width: CGFloat) {
        let rule = NSBox()
        rule.boxType = .separator
        rule.widthAnchor.constraint(equalToConstant: width).isActive = true
        if let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(10, after: previous) }
        stack.addArrangedSubview(rule)
        stack.setCustomSpacing(10, after: rule)
    }

    private static func section(into stack: NSStackView, title: String, summary: UsageSummary, isClaude: Bool, width: CGFloat) {
        let heading = label(title + (summary.plan.map { " · \($0.capitalized)" } ?? ""), size: 12, weight: .semibold)
        stack.addArrangedSubview(heading)
        stack.setCustomSpacing(8, after: heading)

        if summary.allowances.isEmpty {
            stack.addArrangedSubview(label(isClaude ? "Limits unavailable — run claude → /login" : "Allowance unavailable",
                                           size: 11, color: .secondaryLabelColor))
            if isClaude, let rolling = summary.rolling {
                stack.addArrangedSubview(row("Last 5 hours", tokens(rolling.fiveHour), width: width))
                stack.addArrangedSubview(row("Last 7 days", tokens(rolling.week), width: width))
            }
        }
        for allowance in summary.allowances.prefix(3) {
            let reset = allowance.resetsAt.map { Date(timeIntervalSince1970: $0) }
            let expired = reset.map { $0 <= Date() } ?? false
            let remaining = expired ? "Refresh needed" : percent(allowance.remaining) + " left"
            stack.addArrangedSubview(row(allowance.label, remaining, width: width))
            guard !expired else { continue }
            let gauge = NSProgressIndicator()
            gauge.isIndeterminate = false
            gauge.minValue = 0
            gauge.maxValue = 100
            gauge.doubleValue = allowance.remaining
            gauge.controlSize = .small
            gauge.setAccessibilityLabel("\(title) \(allowance.label) remaining")
            gauge.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(gauge)
            var details: [String] = []
            if let left = allowance.estTokensLeft { details.append("≈ \(compact(left)) tokens") }
            if let chats = allowance.estChatsLeft { details.append("≈ \(Int(chats)) chats left") }
            if let reset { details.append("resets \(formatted(reset, as: "MMM d, h:mm a"))") }
            if !details.isEmpty {
                stack.addArrangedSubview(label(details.joined(separator: " · "), size: 10, color: .secondaryLabelColor))
            }
        }
        if summary.allowances.count > 3 {
            stack.addArrangedSubview(label("Open the dashboard for all limits", size: 10, color: .secondaryLabelColor))
        }
        if summary.accountStale && !summary.allowances.isEmpty {
            stack.addArrangedSubview(label("Last available figures", size: 10, color: .secondaryLabelColor))
        }

        if let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(9, after: previous) }
        let isToday = summary.day == formatted(Date(), as: "yyyy-MM-dd")
        stack.addArrangedSubview(row(isToday ? "Tokens today (this Mac)" : "Tokens \(shortDay(summary.day))",
                                     tokens(summary.today.localTokens), width: width))
        stack.addArrangedSubview(row("Chats today", "\(summary.today.activeChats) · \(summary.today.responses) replies", width: width))
        if !isClaude {
            if let accountTokens = summary.today.accountTokens {
                stack.addArrangedSubview(row("Account today", tokens(accountTokens), width: width))
            } else if let last = summary.today.lastReported {
                stack.addArrangedSubview(row("Account · \(shortDay(last.startDate))", tokens(last.tokens), width: width))
            }
        }
    }

    private static func compact(_ value: Double) -> String {
        value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    private static func padded(_ stack: NSStackView, width: CGFloat) -> NSView {
        let size = stack.fittingSize
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: size.height + 24))
        stack.frame = NSRect(x: 14, y: 12, width: width - 28, height: size.height)
        view.addSubview(stack)
        return view
    }

    private static func label(_ value: String, size: CGFloat, weight: NSFont.Weight = .regular,
                              color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    private static func row(_ name: String, _ value: String, width: CGFloat) -> NSStackView {
        let nameField = label(name, size: 12)
        let valueField = label(value, size: 12, weight: .semibold)
        valueField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        valueField.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [nameField, NSView(), valueField])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        return row
    }

    private static func tokens(_ value: Double?) -> String {
        guard let value else { return "Unavailable" }
        return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...2))) + " tokens"
    }

    private static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    private static func formatted(_ date: Date, as format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = eastern
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func shortDay(_ day: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = eastern
        parser.dateFormat = "yyyy-MM-dd"
        return parser.date(from: day).map { formatted($0, as: "MMM d") } ?? day
    }
}
