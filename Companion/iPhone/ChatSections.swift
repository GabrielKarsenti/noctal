import SwiftUI

/// What was done, where it stands and what comes next, written on the Mac.
struct ChatSummarySection: View {
    let store: PhoneStore
    let chat: String
    let tint: Color
    let updated: Date
    let live: Bool
    let now: Date

    var body: some View {
        let note = store.updates[chat]
        let offered = store.snapshot?.offers?.summaries == true
        if offered || note?.update != nil {
            VStack(alignment: .leading, spacing: 16) {
                if let update = note?.update {
                    SummaryPart(name: "Done", text: update.happened, tint: tint)
                    SummaryPart(name: "Now", text: update.now, tint: tint)
                    SummaryPart(name: "Next", text: update.next.isEmpty ? "Nothing needs you." : update.next, tint: tint)
                }
                if note?.working == true {
                    HStack(spacing: 10) {
                        ProgressView()
                        Caption(note?.update == nil ? "Your Mac is reading the chat…" : "Checking for anything newer…")
                    }
                } else if note?.update == nil {
                    Button("Summarize this chat") { store.summarize(chat) }.buttonStyle(BigAction()).disabled(!live)
                }
                if let problem = note?.problem { Text(problem).font(.subheadline).foregroundStyle(Color.caution) }
                if note?.working != true {
                    if let update = note?.update {
                        HStack(alignment: .firstTextBaseline) {
                            Caption("Written \(Copy.age(update.made, now: now).lowercased())" + (updated > update.made ? ", before the latest activity" : ""))
                            Spacer()
                            Button("Update") { store.summarize(chat) }.font(.subheadline.weight(.semibold)).disabled(!live).frame(minHeight: 44)
                        }
                    } else {
                        Caption("Apple’s on-device model on your Mac writes it, so it doesn’t use any of your Codex or Claude plan.")
                    }
                }
            }
        }
    }
}

private struct SummaryPart: View {
    let name: String
    let text: String
    let tint: Color

    var body: some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
