import Foundation
import Darwin

// Optional Claude Code status line. Only the documented two usage windows
// reach disk. The rest of stdin, including session metadata, is never saved.
@main
struct UsageTool {
    struct Window: Codable {
        let used_percentage: Double
        let resets_at: Double
        func valid(now: Double, length: Double) -> Bool {
            (0...100).contains(used_percentage) && resets_at > now && resets_at <= now + length + 300
        }
    }
    struct Limits: Codable {
        var five_hour: Window?
        var seven_day: Window?
    }
    struct Input: Decodable { let rate_limits: Limits? }
    struct Report: Codable {
        let measured: Double
        let rate_limits: Limits
    }
    enum ToolError: Error { case refusal }
    static var home: URL {
        #if INSOMNIA_TEST
        if let directory = ProcessInfo.processInfo.environment["INSOMNIA_TEST_DIRECTORY"] {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        exit(2)
        #else
        return FileManager.default.homeDirectoryForCurrentUser
        #endif
    }
    static let command = #""$HOME/Applications/Noctal.app/Contents/Helpers/insomnia-usage""#
    static func save(_ bytes: Data, to dest: URL) throws {
        let directory = dest.deletingLastPathComponent()
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: directory.path)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == nil else { throw ToolError.refusal }
        try fm.createDirectory(at: directory, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        try bytes.write(to: dest, options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath: dest.path)
    }

    static func settings(_ action: String) throws {
        let file = home.appending(path: ".claude/settings.json")
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: file.path)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath: file.deletingLastPathComponent().path)) == nil
              else { throw ToolError.refusal }
        let original = fm.fileExists(atPath: file.path) ? try Data(contentsOf:file) : nil
        guard var obj = try JSONSerialization.jsonObject(with:original ?? Data("{}".utf8)) as? [String:Any]
              else { throw ToolError.refusal }
        let mine = ["type":"command","command": command]
        let configured = obj["statusLine"] as? [String:String] == mine
        guard configured || obj["statusLine"] == nil else {
            print("There’s already a custom Claude Code status line. Noctal left your settings unchanged.")
            return
        }
        guard action != "--status" && configured != (action == "--enable") else {
            print(configured ? "Claude Code readings are enabled." : "Claude Code readings are off.")
            return
        }
        if action == "--enable" { obj["statusLine"] = mine }
        else { obj.removeValue(forKey:"statusLine") }
        let bytes = try JSONSerialization.data(withJSONObject:obj,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        let check = fm.fileExists(atPath: file.path) ? try Data(contentsOf:file) : nil
        guard check == original else { throw ToolError.refusal }
        try save(bytes + Data([10]), to:file)
        print(action == "--enable"
            ? "Enabled. Start Claude Code and send a message to refresh supported plan limits."
            : "Noctal’s Claude Code status line is off. The last recorded reading retains its timestamp.")
    }

    static func consume() throws {
        let reader = FileHandle.standardInput
        var data = Data()
        while let part = try reader.read(upToCount:32_768), !part.isEmpty {
            if data.count + part.count > 1_048_576 { return }
            data.append(part)
        }
        let now = Date().timeIntervalSince1970
        guard var limits = try JSONDecoder().decode(Input.self, from:data).rate_limits else { return }
        if limits.five_hour?.valid(now:now,length:18_000) != true { limits.five_hour = nil }
        if limits.seven_day?.valid(now:now,length:604_800) != true { limits.seven_day = nil }
        var output: [String] = []
        if let w = limits.seven_day { output.append("\(Int((100 - w.used_percentage).rounded()))% weekly") }
        if let w = limits.five_hour { output.append("\(Int((100 - w.used_percentage).rounded()))% 5h") }
        guard !output.isEmpty else { return }
        let record = Report(measured:now, rate_limits:limits)
        let file = home.appending(path:"Library/Application Support/Insomnia/ClaudeUsage.json")
        try save(JSONEncoder().encode(record),to:file)
        print("Claude remaining · " + output.joined(separator:" · "))
    }

    static func main() {
        _ = umask(0o077)
        if let flag = CommandLine.arguments.dropFirst().first {
            guard ["--status","--enable","--disable"].contains(flag) else { exit(2) }
            do { try settings(flag) }
            catch { print("Couldn’t safely update Claude Code settings. Check the file and its permissions."); exit(1) }
        } else { try? consume() }
    }
}
