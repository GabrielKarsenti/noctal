// Run via the local Install on iPhone launcher. Read-only device selection.
// Only emit a selected device identifier to the private shell variable.
import Foundation

struct List: Decodable {
    struct Hardware: Decodable { let udid: String?, marketingName: String?, platform: String? }
    struct Connection: Decodable { let tunnelState: String? }
    struct Device: Decodable {
        let hardwareProperties: Hardware?
        let connectionProperties: Connection?
        let identifier: String
    }
    struct Payload: Decodable { let devices: [Device] }
    let result: Payload
}

func fail(_ message: String, _ status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

guard CommandLine.arguments.count == 3 else { fail("Run Install on iPhone.command.") }
let list = try JSONDecoder().decode(List.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any],
      let devices = values["ProvisionedDevices"] as? [String],
      let expiry = values["ExpirationDate"] as? Date,
      let entitlements = values["Entitlements"] as? [String:Any],
      (entitlements["application-identifier"] as? String)?.hasSuffix(".local.noctal.phone") == true
else { fail("The local build is missing its development profile.") }
let allowed = Set(devices)
let candidates = list.result.devices.filter { item in
    guard let hw = item.hardwareProperties, let udid = hw.udid else { return false }
    return hw.platform == "iOS" && hw.marketingName == "iPhone 17 Pro" && allowed.contains(udid)
}
guard candidates.count == 1, let phone = candidates.first else {
    fail("Connect the registered iPhone 17 Pro by cable, unlock it and trust this Mac, then reopen the installer. No devices were changed.", 3)
}
guard let state = phone.connectionProperties?.tunnelState, ["connected","disconnected","connecting"].contains(state) else {
    fail("Your iPhone 17 Pro is unavailable. Connect it by cable, unlock it and reopen this installer. No devices were changed.", 3)
}
guard UUID(uuidString:phone.identifier) != nil else { fail("Xcode couldn’t verify the registered phone.") }
print(phone.identifier, expiry.timeIntervalSinceNow < 86_400 ? "renew" : "ready")
