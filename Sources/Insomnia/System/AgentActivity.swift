import Foundation
import Darwin

enum AgentActivity {
    static func isBusy() async -> Bool {
        await idleObservation() != .idle
    }

    static func idleObservation(
        codex files: [URL]?,
        claude directory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/sessions")
    ) async -> MonitorSnapshot.IdleObservation {
        async let claude = claudeObservation(in: directory)
        let rollouts = files?.map { codexActivity(in: $0) }
        let result = await claude
        if result == .busy || rollouts?.contains(true) == true { return .busy }
        guard result == .idle, let rollouts, !rollouts.contains(nil) else { return .unavailable }
        return .idle
    }

    static func idleObservation() async -> MonitorSnapshot.IdleObservation {
        await idleObservation(codex: liveCodexRollouts())
    }

    static func liveCodexRollouts() async -> [URL]? {
        // Only inspect logs held open by a live Codex process. A crashed
        // process can leave a rollout whose last event still says it started.
        guard let result = try? await CancellableCommand().run(
            "/usr/sbin/lsof", ["-nP", "-a", "-u", String(getuid()), "-c", "codex", "-Fn"],
            timeout: 5
        ) else {
            // Retry a failed activity check before treating the agents as idle.
            return nil
        }
        if !result.succeeded {
            // lsof uses exit 1 for an empty selection. Confirm no matching
            // process exists before treating a failed query as idle.
            guard result.status == 1, result.stdout.isEmpty, result.stderr.isEmpty,
                  let running = try? await CancellableCommand().run(
                    "/usr/bin/pgrep", ["-u", String(getuid()), "-x", "codex"], timeout: 2
                  ), running.status == 1, running.stderr.isEmpty else { return nil }
            return []
        }
        guard result.stderr.isEmpty else { return nil }
        let files: [URL] = result.stdout.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("n/"), line.hasSuffix(".jsonl") else { return nil }
            let file = URL(fileURLWithPath: String(line.dropFirst()))
            return file.lastPathComponent.hasPrefix("rollout-") ? file : nil
        }
        // A process without observable rollouts cannot establish idle. An
        // empty selection is handled separately by the no-process check.
        return files.isEmpty ? nil : Array(Set(files))
    }

    private static func claudeObservation(in directory: URL) async -> MonitorSnapshot.IdleObservation {
        guard let result = try? await CancellableCommand().run(
            "/usr/bin/pgrep", ["-u", String(getuid()), "-x", "claude"], timeout: 2
        ), result.stderr.isEmpty else { return .unavailable }
        if result.status == 1 && result.stdout.isEmpty { return .idle }
        guard result.succeeded else { return .unavailable }
        let pids = Set(result.stdout.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) })
        return claudeObservation(in: directory, livePIDs: pids)
    }

    static func claudeObservation(in directory: URL, livePIDs: Set<Int32>) -> MonitorSnapshot.IdleObservation {
        guard !livePIDs.isEmpty,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return .unavailable }

        var confirmed = Set<Int32>()
        for file in files where file.pathExtension == "json" {
            guard let data = LocalMetrics.smallFile(file, max: 128_000),
                  let record = try? JSONDecoder().decode(MacMonitor.SessionMetadata.self, from: data),
                  livePIDs.contains(record.pid) else { continue }
            switch MacMonitor.status(record.status) {
            case .working, .waiting: return .busy
            case .finished:
                // A prompt newer than the last transition can be queued while
                // the previous idle status is still in the session file.
                if let prompted = record.promptedAt,
                   prompted > (record.statusUpdatedAt ?? 0) { return .busy }
                confirmed.insert(record.pid)
            case .unknown, .interrupted: break
            }
        }
        return confirmed == livePIDs ? .idle : .unavailable
    }

    static func codexIsBusy(in file: URL) -> Bool {
        codexActivity(in: file) == true
    }

    static func codexActivity(in file: URL) -> Bool? {
        enum State { case busy, idle, unknown }
        let marker = Data("\"event_msg\"".utf8)
        let transition: State? = LatestLogEvent.find(in: file) { line, oversized in
            guard line.prefix(256).range(of: marker) != nil else { return nil }
            if oversized {
                // Never skip a possible newer transition to declare the Mac idle.
                let header = String(decoding: line, as: UTF8.self)
                return ["task_started","turn_started","turn_complete","task_complete","turn_aborted","task_aborted"]
                    .contains(where: { header.contains($0) }) ? .unknown : nil
            }
            guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  event["type"] as? String == "event_msg",
                  let payload = event["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { return .unknown }
            switch type {
            case "task_started", "turn_started": return .busy
            case "task_complete", "turn_complete", "turn_aborted", "task_aborted": return .idle
            default: return nil
            }
        }
        switch transition {
        case .busy: return true
        case .idle: return false
        case .unknown, nil: return nil
        }
    }
}
