import SwiftUI
import UniformTypeIdentifiers

struct PairLanding: View {
    let store: PhoneStore

    var body: some View {
        SkyPage(title: "Noctal", awake: false) {
        } hero: {
            SkyHero(awake: false, title: "Check in on your Mac",
                    message: "See what Codex and Claude Code are working on, how much of your plan is left, and keep your Mac awake until they’re done.",
                    bodySize: 190) {}
        } ground: {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 18) {
                    PairStep(number: 1, text: "Click the moon in your Mac’s menu bar.")
                    PairStep(number: 2, text: "Choose Noctal for iPhone, then show the pairing code.")
                    PairStep(number: 3, text: "Enter the code here, on the same Wi-Fi.")
                }
                VStack(spacing: 8) {
                    Button("Enter pairing code") { store.scanning = true }.buttonStyle(BigAction())
                    Button("Try sample data") { store.enterExample() }
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    if store.canRetryKey {
                        Button("Unlock saved pairing") { store.loadPair() }.font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    }
                }
                .foregroundStyle(Color.ink)
            }
            .padding(.top, 14)
        }
    }
}

private struct PairStep: View {
    let number: Int
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)").font(.headline).monospacedDigit().foregroundStyle(Color(hex: 0xFFC933)).frame(width: 16)
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Paired, but nothing has arrived yet.
struct LookingForMac: View {
    let store: PhoneStore

    var body: some View {
        SkyPage(title: "Noctal", awake: false, refresh: { await store.refresh(force: true) }) {
            ConnectionButton(store: store, live: false)
        } hero: {
            SkyHero(awake: false, title: "Looking for your Mac",
                    message: store.lastFailure ?? "Keep Noctal open on your Mac. The first connection is quickest on the same Wi-Fi.") {
                Button { Task { await store.refresh(force: true) } } label: { Text(store.busy ? "Connecting…" : "Try again") }
                    .buttonStyle(SkyAction()).disabled(store.busy)
            }
        } ground: {
            Caption("The first time, iPhone asks to find devices on your network. Noctal needs that to reach your Mac.")
                .padding(.top, 14)
        }
    }
}

struct PairCodeView: View {
    let store: PhoneStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var code = ""

    var body: some View {
        let empty = code.trimmingCharacters(in: .whitespaces).isEmpty
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Enter your Mac’s code").font(.title.weight(.bold)).tracking(-0.6)
                        Caption("On your Mac, open Noctal for iPhone from the menu bar moon and choose Show pairing code. Copy the whole code.")
                    }
                    HStack(spacing: 8) {
                        SecureField("Pairing code", text: $code, prompt: Text("Pairing code").foregroundStyle(Color.mist))
                            .textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
                        PasteButton(payloadType: String.self) { strings in
                            Task { @MainActor in code = strings.first ?? code }
                        }
                        .labelStyle(.titleOnly).buttonBorderShape(.capsule).tint(Color.mist)
                    }
                    .padding(.leading, 20).padding(.trailing, 8).frame(minHeight: 56)
                    .background(Color.raised, in: .capsule)
                    Button("Pair") { store.attach(code: code) }.buttonStyle(BigAction()).disabled(empty)
                }
                .padding(24)
            }
            .background(Color.ground.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .foregroundStyle(Color.ink).tint(Color.ink).preferredColorScheme(.dark)
        .onAppear { focused = true }
    }
}

struct ConnectionSettings: View {
    @Bindable var store: PhoneStore
    @State private var choose = false
    @State private var confirm = false
    @State private var issue: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        DetailPage(name: "Connection", awake: store.snapshot?.rule.keepsAwake == true) {
            if store.isSample {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Sample Mac").font(.title.weight(.bold)).tracking(-0.6)
                    Caption("The chats, usage and settings in this demo are made up. Pair your Mac to see your own.")
                }
                Button("Exit demo") { store.unlink() }.buttonStyle(BigAction())
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Your Mac").font(.title.weight(.bold)).tracking(-0.6)
                        Spacer()
                        if store.busy { ProgressView() }
                    }
                    Fact("Pairing", store.menuCode)
                    if let last = store.snapshot {
                        Fact("Last update", Copy.date(last.captured))
                        Fact("Came over", store.source.rawValue)
                        Fact("Chat titles", last.includesTitles ? "Included" : "Hidden")
                    }
                }
                if let failure = store.lastFailure {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(failure).foregroundStyle(Color.caution)
                        Button("Open iPhone settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .fontWeight(.semibold).frame(minHeight: 44)
                    }
                }
                Button("Refresh now") { Task { await store.refreshUsage() } }.buttonStyle(BigAction()).disabled(store.busy)
                VStack(alignment: .leading, spacing: 8) {
                    Heading("Away from Wi-Fi")
                    Caption("On any other network, Noctal reaches your Mac over the internet. Everything is encrypted with your pairing key first, so the relay in between can’t read it.")
                    Caption("Without internet, it connects straight to your Mac when you’re close to it. Keep Wi-Fi turned on for both, even with no network to join.")
                    Caption("As a backup, choose an update folder in iCloud Drive on your Mac and open the same Insomnia folder here.")
                    Button(store.hasFolder ? "Change update folder" : "Choose update folder") { choose = true }
                        .fontWeight(.semibold).frame(minHeight: 44)
                    if store.hasFolder {
                        Button("Disconnect folder") { store.stopFolder() }.fontWeight(.semibold).frame(minHeight: 44)
                    }
                    if let issue { Text(issue).font(.footnote).foregroundStyle(Color.caution) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Heading("On this iPhone")
                    Caption("Noctal keeps the last update and seven days of usage readings. A chat summary arrives only when you ask and isn’t saved. Whole chats and account details stay on your Mac.")
                    Button("Forget Mac", role: .destructive) { confirm = true }
                        .fontWeight(.semibold).foregroundStyle(.red).frame(minHeight: 44)
                }
            }
        }
        .confirmationDialog("Forget this Mac and remove its readings from your iPhone?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Forget Mac", role: .destructive) { store.unlink() }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $choose, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                Task {
                    await store.setFolder(url)
                    issue = store.problem
                    store.problem = nil
                }
            case .failure(let error): issue = error.localizedDescription
            }
        }
    }
}
