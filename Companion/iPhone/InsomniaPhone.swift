import SwiftUI

@main
struct InsomniaPhone: App {
    @State private var store = PhoneStore()
    var body: some Scene {
        WindowGroup {
            PhoneHome(store: store)
        }
    }
}

struct PhoneHome: View {
    @Bindable var store: PhoneStore
    @Environment(\.scenePhase) private var phase

    var body: some View {
        MainPages(store: store)
            .tint(Color.ink)
            .onChange(of: phase) { _, current in
                if current != .active { store.setForeground(false) }
            }
            .task(id: "\(store.revision.uuidString)-\(phase == .active)") {
                if phase == .active {
                    store.setForeground(true)
                    await store.sync()
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            .task { await store.exerciseControlsForSimulator() }
            #endif
            .sheet(item: $store.presenting) { page in
                DetailSheet(store: store, page: page)
            }
            .sheet(isPresented: $store.scanning) { PairCodeView(store: store) }
            .alert("Noctal", isPresented: Binding(get: { store.problem != nil && store.presenting == nil },
                                                  set: { if !$0 { store.problem = nil } })) {
                Button("OK") { store.problem = nil }
            } message: { Text(store.problem ?? "") }
    }
}

private struct MainPages: View {
    @Bindable var store: PhoneStore

    var body: some View {
        if let report = store.snapshot {
            let awake = report.rule.keepsAwake
            TabView(selection: $store.page) {
                Tab("Mac", systemImage: awake ? "sun.max.fill" : "moon.fill", value: PhoneStore.Page.mac) {
                    Clocked(store: store) { now in Dashboard(store: store, value: report, now: now) }
                        .toolbarColorScheme(awake ? .light : .dark, for: .tabBar)
                }
                Tab("Usage", systemImage: "chart.xyaxis.line", value: PhoneStore.Page.usage) {
                    Clocked(store: store) { now in UsagePage(store: store, report: report, now: now) }
                        .toolbarColorScheme(awake ? .light : .dark, for: .tabBar)
                }
                Tab("Settings", systemImage: "switch.2", value: PhoneStore.Page.settings) {
                    MacSettingsPage(store: store, rule: report.rule)
                        .toolbarColorScheme(awake ? .light : .dark, for: .tabBar)
                }
            }
            .tint(awake ? Color(hex: 0x0C4FAE) : Color(hex: 0xC9D6FF))
        } else if store.pair != nil {
            LookingForMac(store: store)
        } else {
            PairLanding(store: store)
        }
    }
}

/// Redraws every ten seconds with the time its content should use: the
/// moment of the reading in the demo, the real time otherwise.
struct Clocked<Content: View>: View {
    let store: PhoneStore
    @ViewBuilder let content: (Date) -> Content
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { clock in
            content(store.isSample ? (store.snapshot?.captured ?? clock.date) : clock.date)
        }
    }
}

private struct DetailSheet: View {
    let store: PhoneStore
    let page: Pane

    var body: some View {
        if case .settings = page {
            ConnectionSettings(store: store)
                .presentationDetents(store.isSample ? [.height(280), .large] : [.large])
        } else {
            Clocked(store: store) { now in
                if let value = store.snapshot {
                    switch page {
                    case .account(let provider): PlanView(agent: provider, snapshot: value, store: store, now: now)
                    case .item(let job):
                        JobView(initial: job, store: store, now: now).presentationDetents([.fraction(0.64), .large])
                    case .sleep: RuleView(store: store, value: value, now: now)
                    case .settings: EmptyView()
                    }
                }
            }
        }
    }
}

/// The room a sky panel has when it stands beside the ground.
struct SkyPanel: Equatable {
    let height: CGFloat
    /// How far the sky reaches past the panel, under the screen's edges.
    let overhang: CGFloat
}

extension EnvironmentValues {
    @Entry var skyPanel: SkyPanel?
    /// A small screen, where the sun and moon give up some room.
    @Entry var smallSky = false
}

/// A page whose sky scrolls away under a pinned header, or on a wide screen
/// stands beside the ground.
struct SkyPage<Hero: View, Trailing: View, Ground: View>: View {
    let title: String
    let awake: Bool
    var overcast = false
    /// Whether a wide screen puts the sky beside the ground.
    var splits = true
    var refresh: (@MainActor () async -> Void)?
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let ground: () -> Ground
    @State private var covered = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let wide = space.size.width > 690
            let margin: CGFloat = wide ? 32 : space.size.width < 370 ? 18 : 24
            let edges = space.safeAreaInsets
            Group {
                if wide && splits {
                    HStack(spacing: 0) {
                        ScrollView {
                            hero().environment(\.colorScheme, .dark).environment(\.skyPanel, SkyPanel(height: space.size.height, overhang: max(edges.leading, edges.trailing)))
                        }
                        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).scrollClipDisabled()
                        .overlay(alignment: .top) { SkyHeader(title: title, trailing: trailing).padding(.horizontal, margin) }
                        .frame(width: space.size.width * 0.49)
                        ScrollView { groundColumn(margin).padding(.top, 20) }
                            .scrollIndicators(.hidden)
                            .refreshable { await refresh?() }
                            .background(groundColor.ignoresSafeArea())
                    }
                    .background { backdrop }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            hero().environment(\.colorScheme, .dark).environment(\.smallSky, space.size.height < 700)
                            groundColumn(margin + max(edges.leading, edges.trailing)).background(groundColor)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .refreshable { await refresh?() }
                    .onScrollGeometryChange(for: Double.self) { scroll in
                        min(1, max(0, (scroll.contentOffset.y + scroll.contentInsets.top) / 70))
                    } action: { _, value in covered = value }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        SkyHeader(title: title, trailing: trailing)
                            .padding(.horizontal, margin + max(edges.leading, edges.trailing))
                            .background { skyTop.opacity(covered).ignoresSafeArea() }
                    }
                    .ignoresSafeArea(.container, edges: .horizontal)
                    .background { backdrop }
                }
            }
            // Sets the status bar: over the sky, so always white, except on
            // a wide screen, where the clock can sit beside the ground.
            .preferredColorScheme(wide && awake ? .light : .dark)
        }
        .animation(.smooth(duration: reduceMotion ? 0.3 : SkyScene.turnTime), value: awake)
    }

    private var skyTop: some View {
        (awake ? SkyColor.dayTop : SkyColor.nightTop).saturation(overcast ? 0.25 : 1)
    }
    private var groundColor: some View { Color.ground.environment(\.colorScheme, awake ? .light : .dark) }
    /// What shows when the page is pulled past either end.
    private var backdrop: some View { VStack(spacing: 0) { skyTop; groundColor }.ignoresSafeArea() }
    private func groundColumn(_ margin: CGFloat) -> some View {
        ground()
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, margin).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.ink)
            .environment(\.colorScheme, awake ? .light : .dark)
    }
}

private struct SkyHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.title2.weight(.bold)).tracking(-0.4).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing().dynamicTypeSize(...DynamicTypeSize.xxLarge).layoutPriority(1)
        }
        .frame(minHeight: 48).padding(.bottom, 4).environment(\.colorScheme, .dark)
    }
}

/// The words and buttons under the sun or moon, with the scene behind them.
struct SkyHero<Actions: View>: View {
    let awake: Bool
    var overcast = false
    let title: String
    let message: String
    var bodySize: CGFloat = 150
    @ViewBuilder let actions: () -> Actions
    @Environment(\.skyPanel) private var panel
    @Environment(\.smallSky) private var small

    var body: some View {
        let short = panel.map { $0.height < 600 } == true
        let size = short ? 92 : small ? bodySize * 0.72 : bodySize
        // In a panel the header lies over the sky instead of above it.
        let top: CGFloat = panel == nil ? 12 : 56
        Clock { date in
            VStack(spacing: 0) {
                Color.clear.frame(height: top + size + (short ? 16 : 24))
                Text(title).font(short ? .title2.weight(.bold) : .title.weight(.bold)).tracking(-0.5)
                    .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity).animation(.easeOut(duration: 0.2), value: title)
                Balanced {
                    Text(message).font(.body).foregroundStyle(.white.opacity(0.92)).contentTransition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: message)
                }
                .padding(.top, short ? 4 : 7).frame(maxWidth: 360)
                actions().padding(.top, short ? 14 : 20)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24).padding(.bottom, (short ? 20 : 38) + Horizon.rise)
            .frame(maxWidth: .infinity, minHeight: panel?.height, alignment: .top)
            .background {
                SkyScene(awake: awake, phase: MoonPhase(date: date), bodySize: size,
                         bodyCenter: size / 2 + top, overcast: overcast)
                    .environment(\.colorScheme, awake ? .light : .dark)
                    .padding(.horizontal, -(panel?.overhang ?? 0))
            }
        }
    }

    /// The real time, for the moon. The demo's clock is fixed, its moon isn't.
    private struct Clock<Content: View>: View {
        @ViewBuilder let content: (Date) -> Content
        var body: some View {
            TimelineView(.periodic(from: .now, by: 1800)) { content($0.date) }
        }
    }
}
