import Charts
import SwiftUI

/// The Usage tab: both weekly balances over time, and where tokens went.
struct UsagePage: View {
    let store: PhoneStore
    let report: MonitorSnapshot
    let now: Date
    @State private var provider: AgentName?
    @State private var days = 7

    var body: some View {
        let jobs = report.allJobs.filter { provider == nil || $0.provider == provider }
        let trail = store.data.trail.filter {
            (provider == nil || $0.agent == provider) && $0.date >= now.addingTimeInterval(-Double(days) * 86_400)
        }.sorted { $0.date < $1.date }
        SkyPage(title: "Usage", awake: report.rule.keepsAwake, overcast: !(store.isSample || store.isLive(at: now)),
                splits: false, refresh: { await store.refresh(force: true) }) {
            Picker("Period", selection: $days) {
                Text("7 days").tag(7)
                Text("24 hours").tag(1)
            }
            .pickerStyle(.segmented).fixedSize()
        } hero: {
            LowSky(awake: report.rule.keepsAwake)
        } ground: {
            VStack(alignment: .leading, spacing: 34) {
                VStack(alignment: .leading, spacing: 18) {
                    Picker("App", selection: $provider) {
                        Text("Both").tag(AgentName?.none)
                        ForEach(AgentName.allCases) { Text($0.rawValue).tag(AgentName?.some($0)) }
                    }
                    .pickerStyle(.segmented)
                    BalanceChart(trail: trail, start: now.addingTimeInterval(-Double(days) * 86_400), end: now)
                }
                TokensByModel(jobs: jobs)
                TokensByChat(store: store, jobs: jobs)
                Caption("This covers the chats in your Mac’s last update. Open Usage dashboard on your Mac for the full history.")
            }
            .padding(.top, 10)
        }
    }
}

/// A strip of sky for pages that are mostly ground.
private struct LowSky: View {
    let awake: Bool
    var body: some View {
        Horizon()
            .frame(maxWidth: .infinity).padding(.top, 16)
            .background {
                LinearGradient(colors: awake ? [SkyColor.dayTop, Color(hex: 0x3D8EE3)] : [SkyColor.nightTop, Color(hex: 0x1A274F)],
                               startPoint: .top, endPoint: .bottom)
            }
            .environment(\.colorScheme, awake ? .light : .dark)
    }
}

struct BalanceChart: View {
    let trail: [TrailPoint]
    let start: Date
    let end: Date
    var height: CGFloat = 210
    @State private var picked: Date?
    @Environment(\.dynamicTypeSize) private var type

    private var agents: [AgentName] { AgentName.allCases.filter { agent in trail.contains { $0.agent == agent } } }
    /// The last reading at or before a moment.
    private func reading(_ agent: AgentName, at date: Date) -> TrailPoint? {
        let own = trail.filter { $0.agent == agent }
        return own.last { $0.date <= date } ?? own.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if trail.count >= 2 {
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
                layout {
                    ForEach(agents) { agent in
                        if let point = reading(agent, at: picked ?? end) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("\(Int(point.remaining.rounded()))%").font(.title.weight(.bold)).tracking(-0.8)
                                    .monospacedDigit().foregroundStyle(agent.tint).contentTransition(.numericText()).fixedSize()
                                Text(agent.rawValue).font(.subheadline).foregroundStyle(Color.mist).fixedSize()
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if !type.isAccessibilitySize { Spacer(minLength: 0) }
                    Text(picked.map { Copy.soon($0, now: end) } ?? "Left now").font(.subheadline).foregroundStyle(Color.mist)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Chart {
                    ForEach(trail) { point in
                        LineMark(x: .value("Time", point.date), y: .value("Left", point.remaining),
                                 series: .value("App", point.agent.rawValue))
                            .foregroundStyle(point.agent.tint).interpolationMethod(.monotone)
                            .lineStyle(.init(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                    }
                    if let picked {
                        RuleMark(x: .value("Time", picked)).foregroundStyle(Color.mist.opacity(0.5)).lineStyle(.init(lineWidth: 1))
                    }
                    ForEach(agents) { agent in
                        if let point = reading(agent, at: picked ?? end) {
                            PointMark(x: .value("Time", point.date), y: .value("Left", point.remaining))
                                .symbolSize(110).foregroundStyle(agent.tint)
                        }
                    }
                }
                .chartXSelection(value: $picked)
                .chartYScale(domain: 0...100)
                .chartXScale(domain: max(start, trail[0].date)...end.addingTimeInterval(end.timeIntervalSince(start) * 0.03))
                .chartYAxis {
                    AxisMarks(values: [0, 50, 100]) { mark in
                        AxisGridLine().foregroundStyle(Color.fine)
                        AxisValueLabel { Text("\(mark.as(Int.self) ?? 0)%").foregroundStyle(Color.mist) }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel(format: end.timeIntervalSince(start) > 172_800 ? .dateTime.weekday(.abbreviated) : .dateTime.hour())
                            .foregroundStyle(Color.mist)
                    }
                }
                .frame(height: height)
                .accessibilityLabel("Weekly balance over time")
            } else {
                Caption("The chart starts after two readings at least 15 minutes apart.")
            }
        }
    }
}

private struct TokensByModel: View {
    let jobs: [WorkItem]

    var body: some View {
        let counted = jobs.filter { $0.tokens != nil }
        let models = Dictionary(grouping: counted) { ModelKey(name: $0.model ?? "Unknown model", agent: $0.provider) }
            .map { (key: $0.key, total: $0.value.reduce(0) { $0 + ($1.tokens ?? 0) }) }
            .sorted { $0.total > $1.total }
        let total = models.reduce(0) { $0 + $1.total }
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Heading("Tokens")
                Spacer()
                Text(total.formatted()).font(.title3.weight(.semibold)).monospacedDigit()
            }
            if counted.isEmpty {
                Caption("These chats have no recorded token counts.")
            } else {
                ForEach(models, id: \.key) { model in
                    VStack(alignment: .leading, spacing: 2) {
                        Fact(Copy.model(model.key.name), model.total.formatted())
                        Level(remaining: Double(model.total) / Double(max(1, total)) * 100, tint: model.key.agent.tint, height: 8)
                    }
                }
                if jobs.contains(where: { $0.partial || $0.tokens == nil }) {
                    Caption("Counted in \(counted.count) of \(jobs.count) chats. Some logs are partial.")
                }
            }
        }
    }

    private struct ModelKey: Hashable { let name: String; let agent: AgentName }
}

private struct TokensByChat: View {
    let store: PhoneStore
    let jobs: [WorkItem]
    @State private var query = ""

    var body: some View {
        let found = jobs.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || ($0.model ?? "").localizedCaseInsensitiveContains(query)
        }
        VStack(alignment: .leading, spacing: 12) {
            Heading("Chats")
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.mist)
                TextField("Search", text: $query, prompt: Text("Search chats or models").foregroundStyle(Color.mist))
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).foregroundStyle(Color.mist)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 46).background(Color.raised, in: .capsule)
            if found.isEmpty { Caption(query.isEmpty ? "No chats yet." : "No chats match “\(query)”.") }
            ForEach(found) { job in
                Button { store.presenting = .item(job) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.title).font(.body.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                            Text(job.provider.rawValue).font(.subheadline).foregroundStyle(job.provider.tint)
                        }
                        Spacer(minLength: 0)
                        Text(job.tokens?.formatted() ?? "—").monospacedDigit().foregroundStyle(Color.mist)
                    }
                    .padding(.vertical, 5).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityElement(children: .combine)
            }
        }
    }
}
