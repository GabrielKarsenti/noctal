import Foundation

/// Read small events newest first. A rollout can contain a multi-megabyte
/// image on one line. Keep only a prefix for an oversized record, so it cannot
/// obscure earlier transitions or cause quadratic allocations on the Mac.
enum LatestLogEvent {
    static func find<T>(in file: URL, budget: UInt64 = .max,
                        matching: (Data, Bool) -> T?) -> T? {
        guard let input = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? input.close() }
        guard var offset = try? input.seekToEnd() else { return nil }
        let lower = offset > budget ? offset - budget : 0
        let limit = 512 * 1024
        let newline = Data([10])
        var tail = Data()
        var oversized = false
        while offset > lower {
            let size = Int(min(offset - lower, 64 * 1024))
            offset -= UInt64(size)
            guard (try? input.seek(toOffset:offset)) != nil,
                  let bytes = try? input.read(upToCount:size), bytes.count == size else { return nil }
            var top = bytes.endIndex
            while true {
                let marker = bytes.range(of:newline,options:.backwards,in:bytes.startIndex..<top)
                let start = marker?.upperBound ?? bytes.startIndex
                let slice = bytes[start..<top]
                if slice.count + tail.count > limit { oversized = true }
                if oversized {
                    // Carry only the first bytes across boundaries until the
                    // start of the record is found.
                    tail = Data((slice.prefix(256) + tail.prefix(256)).prefix(256))
                } else if !slice.isEmpty {
                    var line = Data(slice)
                    line.append(tail)
                    tail = line
                }
                guard let marker else { break }
                if !tail.isEmpty, let value = matching(tail,oversized) { return value }
                tail.removeAll(keepingCapacity:false)
                oversized = false
                top = marker.lowerBound
            }
        }
        if lower == 0, !tail.isEmpty { return matching(tail,oversized) }
        return nil
    }
}
