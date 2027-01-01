import Foundation
import RelayCore

/// Each gap joins two uniquely matched, consecutive observations in one
/// uninterrupted interval. Progress is measured on the destination clock.
struct DeliveryIsolation {
    struct Observation {
        let gap: PacketSpacing.Gap
        let oppositeSends: Int
        let longestQuietUS: UInt32
        var spacingIncreaseUS: Int64 { Int64(gap.destinationUS) - Int64(gap.sourceUS) }
    }

    let observations: [Observation]
    let matched: Int
    let excluded: Int
    let clipped: Bool

    init(source: RelayDeliveryTrace, destination: RelayDeliveryTrace, grants: Bool) {
        let spacing = PacketSpacing(source: source, destination: destination, grants: grants)
        matched = spacing.matched
        clipped = spacing.clipped
        excluded = spacing.discontinuous + spacing.ambiguous + spacing.reordered
        // Each media worker also originates the opposite direction. A send
        // inside a gap proves that worker ran then. No send proves nothing.
        let opposite = destination.events.filter { $0.isGrant != grants && $0.index == 0 }
        var cursor = 0
        var rows: [Observation] = []
        for gap in spacing.gaps {
            let start = gap.previous.microseconds, end = gap.returning.microseconds
            var last = start, longest: UInt32 = 0, n = 0
            while cursor < opposite.count && opposite[cursor].microseconds < end {
                let event = opposite[cursor]
                cursor += 1
                guard event.interval == gap.previous.interval, event.microseconds > start else { continue }
                longest = max(longest, event.microseconds - last)
                last = event.microseconds
                n += 1
            }
            rows.append(Observation(gap: gap, oppositeSends: n, longestQuietUS: max(longest, end - last)))
        }
        observations = rows
    }

    func lines(name: String, thresholdUS: UInt32, opposite: String) -> [String] {
        let selected = observations.filter { $0.gap.sourceUS <= thresholdUS }
        let active = selected.filter { $0.oppositeSends > 0 }
        var lines = [
            "\(name) · \(matched) matched events" + (clipped ? " (bounded prefix)" : ""),
            "Destination gaps >100 ms · \(observations.count) adjacent matches, \(excluded) excluded edges",
            "Source spacing ≤\(thresholdUS / 1000) ms · \(selected.count), \(active.count) with \(opposite) inside"
        ]
        if let worst = selected.max(by: { $0.spacingIncreaseUS < $1.spacingIncreaseUS }) {
            let g = worst.gap
            lines.append("Largest spacing increase · \(g.previous.id)[\(g.previous.index)] → \(g.returning.id)[\(g.returning.index)] " +
                "· \(g.sourceUS) → \(g.destinationUS) µs (+\(worst.spacingIncreaseUS))")
            lines.append("Within that gap · \(worst.oppositeSends) \(opposite), longest span without one \(worst.longestQuietUS) µs")
        }
        return lines
    }
}

extension MediaTimingComparison {
    func isolationSummary() throws -> String {
        guard let a = mac.deliveryTrace, let b = phone.deliveryTrace else {
            throw Invalid("Delivery isolation requires two Debug traces.")
        }
        let audio = DeliveryIsolation(source: a, destination: b, grants: false)
        let grants = DeliveryIsolation(source: b, destination: a, grants: true)
        guard audio.matched > 0 else { throw Invalid("No matched media fragments.") }
        var lines = audio.lines(name: "Audio Mac → iPhone", thresholdUS: 20_000, opposite: "grant issues")
        lines += grants.lines(name: "Grants iPhone → Mac", thresholdUS: 60_000, opposite: "audio submissions")
        lines.append("Whole-stream worker timings · independent maxima, not components of the same gap")
        for (report, label, keys) in [
            (mac, "Mac", ["captureToDequeue", "localSendCompletion", "grantCallbackToRequest", "grantRequestToCallback"]),
            (phone, "iPhone", ["grantLocalCompletion", "gapCallbackToRequest", "gapRequestToCallback", "longGapWithoutTick"])
        ] {
            for key in keys {
                guard let t = report.timings[key], t.sampleCount > 0 else {
                    lines.append("\(label) \(key) · unavailable")
                    continue
                }
                lines.append("\(label) \(key) · n=\(t.sampleCount) max=\(t.maximumNanoseconds) ns")
            }
        }
        lines.append("Spacing changes measure delivery variation. No one-way latency or individual radio hop is identified.")
        if let history = phone.audioSessions {
            func value(_ v: Int?) -> String { v.map(String.init) ?? "?" }
            lines.append("iPhone stopped activations · \(history.activations.count) saved, \(history.omitted) omitted")
            for (i, item) in history.activations.enumerated() {
                lines.append("#\(i + 1) \(item.preference.rawValue) request \(value(item.requestedUS)) µs · " +
                    "\(item.samples) observations, I/O changes \(item.durationChanges), output changes \(item.outputChanges), " +
                    "rate changes \(item.rateChanges), max quantum \(item.maximumQuantumFrames), prime \(item.primeFrames) frames")
                for (phase, reading) in [("first", item.first), ("last", item.last)] {
                    guard let reading else { continue }
                    lines.append("  \(phase) \(reading.outputType) \(value(reading.sampleRateHz)) Hz · " +
                        "preferred \(value(reading.preferredUS)), actual \(value(reading.actualUS)), " +
                        "output latency \(value(reading.outputLatencyUS)) µs")
                }
            }
        } else {
            lines.append("iPhone per-activation history · unavailable")
        }
        return lines.joined(separator: "\n")
    }
}
