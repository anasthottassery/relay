import Foundation
import RelayCore

// Use stream-scoped counters, never the incident prefix or a session's
// cumulative totals. The caller has already paired both endpoints by ID.
extension MediaTimingComparison {
    private static func sum(_ values: [UInt64]) throws -> UInt64 {
        var total: UInt64 = 0
        for value in values {
            guard value <= UInt64.max - total else { throw Invalid("Counter overflow.") }
            total += value
        }
        return total
    }

    func freshnessSummary() throws -> String {
        let c = phone.counts, t = phone.timings
        let reasons = RelayCaptureGrants.Rejection.allCases
        let rejected = try Self.sum(reasons.map { mac.counts[$0.rawValue, default: 0] })
        let paused = mac.counts["rejectedWhilePaused", default: 0]
        guard paused <= rejected else { throw Invalid("Paused rejections exceed all rejections.") }
        let causes = ["assemblyStall", "staleFragments", "expiredOutputs"]
        let starts = try Self.sum(causes.map { c[$0, default: 0] })
        let complete = c["freshOutput", default: 0]
        let interrupted = try Self.sum([c["endedWhileProbing", default: 0], c["endedBeforeFreshOutput", default: 0]])
        guard try Self.sum([complete, interrupted]) <= starts else { throw Invalid("Excess probe outcomes.") }
        var lines = [
            "Mac withheld \(rejected) · \(paused) during observed pause · \(rejected - paused) outside pause",
            "Reasons including pause · " + reasons.map { "\($0.rawValue) \(mac.counts[$0.rawValue, default: 0])" }.joined(separator: ", "),
            "iPhone probe starts \(starts) · fresh handoffs \(complete) · interrupted \(interrupted)",
            causes.map { "\($0) \(c[$0, default: 0])" }.joined(separator: ", ")
        ]
        func ms(_ ns: UInt64) -> String { String(format: "%.3f", Double(ns) / 1e6) }
        if starts > 0, starts == complete, c["echoAccepted"] == starts,
           let probe = t["probing"], let assembly = t["echoToAssembly"],
           let source = t["echoToFreshOutput"], let total = t["recoveryToFreshOutput"],
           [probe, assembly, source, total].allSatisfy({ $0.sampleCount == starts && $0.totalNanoseconds < .max }),
           assembly.totalNanoseconds <= source.totalNanoseconds,
           total.totalNanoseconds >= source.totalNanoseconds,
           total.totalNanoseconds - source.totalNanoseconds == probe.totalNanoseconds {
            let handoff = source.totalNanoseconds - assembly.totalNanoseconds
            lines.append("Probe phase totals (ms) · waiting \(ms(probe.totalNanoseconds)) · echo to assembly " +
                         "\(ms(assembly.totalNanoseconds)) · assembly to source \(ms(handoff)) · total \(ms(total.totalNanoseconds))")
        } else if starts > 0 {
            lines.append("Probe phase split unavailable. Incomplete or inconsistent observation sets.")
        }

        let gaps = c["fragmentGap", default: 0]
        lines.append("Active fragment gaps over 100 ms · \(gaps)")
        guard let opened = c["gapReturnStarted"] else {
            lines.append("No ordinary return windows recorded. Older builds lack these measurements.")
            return lines.joined(separator: "\n")
        }
        let finished = t["gapReturnToSource"]?.sampleCount ?? 0
        let ineligible = c["gapFirstIneligible", default: 0]
        let probed = c["gapReturnProbed", default: 0]
        let cut = try Self.sum([c["gapReturnSuperseded", default: 0], c["gapReturnReset", default: 0]])
        let closed = try Self.sum([finished, probed, cut])
        guard opened > 0, closed <= opened, ineligible <= opened,
              try Self.sum([opened, c["gapDuringEchoReturn", default: 0]]) == gaps else {
            throw Invalid("Inconsistent return window counts.")
        }
        lines.append("Ordinary returns \(opened) · first ineligible \(ineligible) · fresh \(finished) · " +
                     "probe \(probed) · superseded/reset \(cut) · open \(opened - closed)")
        if let timing = t["gapReturnToSource"], finished > 0 {
            let bounds = RelayTimingSummary.bucketUpperBoundsMilliseconds
            guard let edge = bounds.firstIndex(of: 20), timing.bucketCounts.count == bounds.count + 1,
                  try Self.sum(timing.bucketCounts) == finished else { throw Invalid("Invalid handoff histogram.") }
            let timely = try Self.sum(Array(timing.bucketCounts[...edge]))
            lines.append("Source within 20 ms · \(timely) of \(finished) completed · max \(ms(timing.maximumNanoseconds)) ms")
        }
        let early = c["gapSourceBeforeAssembly", default: 0]
        let phases = ["gapUntilEligible", "gapEligibleToAssembly", "gapAssemblyToSource"]
        guard early <= finished, phases.allSatisfy({ (t[$0]?.sampleCount ?? 0) == finished - early }) else {
            throw Invalid("Mismatched return phase counts.")
        }
        lines.append("Source before a new assembly \(early) · measured assembly path \(finished - early)")
        if finished > early {
            lines.append("Mean ms for assembly path · " + phases.map {
                let ns = t[$0]?.totalNanoseconds ?? 0
                return "\($0) \(ms(ns / (finished - early)))"
            }.joined(separator: ", "))
        }
        lines.append("Empty handoffs before repair · before assembly \(c["gapEmptyBeforeAssembly", default: 0]) " +
                     "· after assembly \(c["gapEmptyAfterAssembly", default: 0]) · late assemblies \(c["gapLateAssemblies", default: 0])")
        lines.append("Handoff timing is local. Late assemblies and empty slots can overlap.")
        return lines.joined(separator: "\n")
    }
}
