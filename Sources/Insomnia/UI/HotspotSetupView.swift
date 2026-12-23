import SwiftUI

struct HotspotSetupView: View {
    let manager: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("iPhone hotspot", systemImage: "personalhotspot").font(.headline)
            Text("While Noctal is On, it will try your hotspot after Wi-Fi has been disconnected for 5 seconds, and keep retrying if needed.")
                .font(.callout)
            TextField("iPhone hotspot name", text: $name).textFieldStyle(.roundedBorder)
            SecureField("Hotspot password", text: $password).textFieldStyle(.roundedBorder)
            Text("On your iPhone, turn on Personal Hotspot → Allow Others to Join. Keep the phone nearby. Allow Noctal access to Location Services when prompted so macOS can find the hotspot.")
                .font(.caption).foregroundStyle(.secondary)
            Text("The password is saved in your Mac’s login Keychain.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { name = manager.config.hotspotSSID }
    }

    private func save() {
        let ssid = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try KeychainStore().set(service: KeychainStore.service, account: ssid, value: password)
            var config = manager.config
            config.hotspotSSID = ssid
            try manager.store.saveConfig(config)
            manager.config = config
            manager.services?.locationPermission.requestWhenInUse()
            dismiss()
        } catch {
            self.error = "Could not save hotspot: \(error.localizedDescription)"
        }
    }
}
