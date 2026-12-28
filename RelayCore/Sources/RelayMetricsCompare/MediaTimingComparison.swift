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
        let gaps = phone.incidents.filter { $0.kind == "fragmentGap" }
        let longTicks = gaps.filter { ($0.longestTickGapNS ?? 0) > 20_000_000 }
        lines.append("\nRecorded fragment gaps over 100 ms: \(gaps.count). With a tick gap over 20 ms: \(longTicks.count).")
        for kind in ["submissionGap", "firstSubmissionAfterRejection"] {
            let sequences = Set(mac.incidents.filter { $0.kind == kind }.compactMap(\.sequence))
            let matches = gaps.compactMap(\.sequence).filter(sequences.contains)
            lines.append("Same returning sequence as \(kind): \(matches.count)")
        }
        lines.append("Matching IDs are clues only. Reordering, missing callbacks and the incident cap can hide matches.")
        return lines.joined(separator: "\n")
    }
}
