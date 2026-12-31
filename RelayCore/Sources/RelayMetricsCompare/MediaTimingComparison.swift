import Foundation
import RelayCore

/// Pair a phone export with the same stream on the Mac. No dependence on
/// synchronised clocks, filenames, the log's local time zone or PID reuse.
struct MediaTimingComparison {
    struct Invalid: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    let phone: RelayMediaStreamReport
    let mac: RelayMediaStreamReport

    init(phoneReport: RelayMetricsReport, macData: Data) throws {
        guard phoneReport.snapshot.endpoint == .iosEndpoint,
              let receiver = phoneReport.snapshot.counters.lastMediaStream else {
            throw Invalid("Expected an iPhone export with stream timing.")
        }
        phone = receiver
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let report = try? decoder.decode(RelayMetricsReport.self, from: macData) {
            guard report.snapshot.endpoint == .macEndpoint,
                  let sender = report.snapshot.counters.lastMediaStream else {
                throw Invalid("Expected a Mac export with stream timing.")
            }
            mac = sender
        } else {
            mac = try Self.extractStream(receiver.streamID, log: macData)
        }
        guard phone.streamID == mac.streamID else { throw Invalid("Media stream IDs differ.") }
    }

    // Unified log splits the sender JSON across numbered entries on disconnect.
    // Require a complete set. Never combine parts belonging to different streams.
    private static func extractStream(_ id: UUID, log: Data) throws -> RelayMediaStreamReport {
        struct Line: Decodable { let eventMessage: String? }
        let decoder = JSONDecoder()
        let prefix = "Media diagnostics \(id.uuidString) "
        var pieces = [Int: Substring]()
        var total: Int?
        for bytes in log.split(separator: 10) {
            let line = try decoder.decode(Line.self, from: Data(bytes))
            guard let message = line.eventMessage, message.hasPrefix(prefix) else { continue }
            let fields = message.dropFirst(prefix.count).split(separator: " ", maxSplits: 1)
            guard fields.count == 2 else { throw Invalid("Malformed media chunk.") }
            let index = fields[0].split(separator: "/", omittingEmptySubsequences: false)
            guard index.count == 2, let n = Int(index[0]), let size = Int(index[1]),
                  n > 0, n <= size, size <= 256, total == nil || total == size,
                  pieces[n] == nil || pieces[n] == fields[1] else {
                throw Invalid("Inconsistent media chunks.")
            }
            total = size
            pieces[n] = fields[1]
        }
        guard let total, total == pieces.count else {
            throw Invalid("No complete Mac trace for this stream. Use the matching Mac JSON export.")
        }
        let joined = pieces.keys.sorted().compactMap { pieces[$0] }.joined()
        return try decoder.decode(RelayMediaStreamReport.self, from: Data(joined.utf8))
    }

    // A capped incident list is useful for matching IDs, never as the
    // denominator for a stream. Use only stream-scoped measurements here.
    private static func intervals(_ timing: RelayTimingSummary?, above limit: UInt64 = 100) -> String {
        guard let timing, timing.sampleCount > 0 else { return "unavailable" }
        let bounds = RelayTimingSummary.bucketUpperBoundsMilliseconds
        let counts = timing.bucketCounts
        guard counts.count == bounds.count + 1,
              let first = bounds.firstIndex(of: 1), let last = bounds.firstIndex(of: limit) else {
            return "incompatible histogram"
        }
        // Subtract checked counts so a malformed file cannot overflow a sum.
        var remaining = timing.sampleCount
        var short: UInt64 = 0
        var long: UInt64 = 0
        for (index, count) in counts.enumerated() {
            guard count <= remaining else { return "inconsistent histogram" }
            remaining -= count
            if index == first { short = timing.sampleCount - remaining }
            if index == last { long = remaining }
        }
        guard remaining == 0 else { return "inconsistent histogram" }
        return "\(timing.sampleCount) intervals, \(short) <=1 ms, \(long) >\(limit) ms"
    }

    private var deliverySummary: [String] {
        var lines = [
            "Full stream · compare spacing within each endpoint",
            "Mac PCM submissions · \(Self.intervals(mac.timings["submissionInterval"]))",
            "iPhone grant issues · \(Self.intervals(phone.timings["grantIssueInterval"]))",
            "Mac grant arrivals · \(Self.intervals(mac.timings["grantArrivalInterval"]))"
        ]
        if let gaps = phone.counts["fragmentGap"], gaps > 0 {
            let tick = phone.timings["longGapWithoutTick"]
            let coverage = tick?.sampleCount == gaps ? Self.intervals(tick, above: 20) : "incomplete coverage"
            lines.append("iPhone active fragment gaps >100 ms · \(gaps)")
            lines.append("Longest tick-free span per gap · \(coverage)")
        } else {
            lines.append("No active fragment gaps recorded. This does not prove continuous audio.")
        }
        lines.append("PCM submissions and fragments have different units. Counts are not packet loss.")
        return lines
    }

    var summary: String {
        var lines = ["One matching media stream. Durations in ms, measured on each local clock."]
        for (name, trace) in [("Mac", mac), ("iPhone", phone)] {
            lines.append("\n\(name) · \(trace.omittedIncidents) incidents omitted")
            for (key, timing) in trace.timings.sorted(by: { $0.key < $1.key }) where timing.sampleCount > 0 {
                let mean = Double(timing.totalNanoseconds) / Double(timing.sampleCount) / 1e6
                let maximum = Double(timing.maximumNanoseconds) / 1e6
                lines.append("\(key)  n=\(timing.sampleCount) " + String(format: "mean %.3f  max %.3f", mean, maximum))
            }
            for (key, n) in trace.counts.sorted(by: { $0.key < $1.key }) { lines.append("\(key)  \(n)") }
        }
        lines.append("")
        lines.append(contentsOf: deliverySummary)
        if let sender = mac.deliveryTrace, let receiver = phone.deliveryTrace {
            lines.append("")
            let audio = PacketSpacing(source: sender, destination: receiver, grants: false)
            let grants = PacketSpacing(source: receiver, destination: sender, grants: true)
            lines.append(contentsOf: audio.summary)
            lines.append(contentsOf: grants.summary)
            lines.append(contentsOf: audio.grantOverlap(with: grants).summary)
            lines.append("Spacing compares local intervals. It does not measure one-way latency.")
        } else {
            lines.append("Packet spacing unavailable. Both endpoints need a Debug trace.")
        }
        let gaps = phone.incidents.filter { $0.kind == "fragmentGap" }
        let longTicks = gaps.filter { ($0.longestTickGapNS ?? 0) > 20_000_000 }
        lines.append("\nRetained fragment gaps over 100 ms: \(gaps.count). With a tick gap over 20 ms: \(longTicks.count).")
        for kind in ["submissionGap", "firstSubmissionAfterRejection"] {
            let sequences = Set(mac.incidents.filter { $0.kind == kind }.compactMap(\.sequence))
            let matches = gaps.compactMap(\.sequence).filter(sequences.contains)
            lines.append("Same returning sequence as \(kind): \(matches.count)")
        }
        lines.append("Matching IDs are clues only. Reordering, missing callbacks and the incident cap can hide matches.")
        return lines.joined(separator: "\n")
    }
}
