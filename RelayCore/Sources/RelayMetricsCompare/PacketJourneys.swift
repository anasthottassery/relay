import Foundation
import RelayCore

/// Offline only. Keep the observation at the deadline separate from what
/// eventually arrived, what was copied and what the read cursor consumed.
struct PacketJourneys {
    typealias Miss = RelayPacketReception.Miss
    typealias Render = RelayPacketRender.Row
    typealias State = RelayPacketDispatch.State
    typealias Invalid = MediaTimingComparison.Invalid
    let table: String
    let summary: String

    private static func evidence(_ miss: Miss, sender: State) -> String {
        if miss.ambiguous || sender == .ambiguous { return "ambiguous" }
        if miss.decision == .skipped { return "timerSkipped" }
        if miss.decision == .expired { return "expiredAtHandoff" }
        if miss.decision == .partial { return "partialAtHandoff" }
        let seen = miss.arrivalOffsetsUS
        let before = seen.indices.filter { (seen[$0] ?? .max) <= 0 }
        if before.isEmpty {
            if !seen.isEmpty { return "firstCallbackLate" }
            switch sender {
            case .completed: return "noCallbackObserved"
            case .unknown, .pending, .inFlight, .ambiguous: return "unknown"
            case .sendFailed: return "localSendFailure"
            default: return "withheldOnMac"
            }
        }
        let eligible = before.filter { miss.eligibleMask & (1 << $0) != 0 }
        if eligible.isEmpty { return "noEligibleFragment" }
        if eligible.count < seen.count { return "incompleteAtHandoff" }
        return "eligibleButEmpty"
    }

    private static func validate(_ m: Miss) throws {
        let offsets = m.arrivalOffsetsUS
        guard offsets.count <= 4, offsets.isEmpty || offsets.contains(where: { $0 != nil }),
              (0...480).contains(m.retainedFrames), (m.retainedFrames > 0) == (m.decision == .partial),
              (m.assembly == nil) == (m.assemblyOffsetUS == nil) else {
            throw Invalid("Invalid receiver evidence at sequence \(m.sequence).")
        }
        var present: UInt8 = 0
        for i in offsets.indices where offsets[i] != nil { present |= 1 << i }
        guard (m.probingMask | m.eligibleMask) & ~present == 0 else {
            throw Invalid("Grant evidence has no matching callback at sequence \(m.sequence).")
        }
    }

    init(_ comparison: MediaTimingComparison) throws {
        guard let sent = comparison.mac.packetDispatch, let received = comparison.phone.packetReception else {
            throw Invalid("Use matching Debug sender and Video sync receiver builds with packet tracing.")
        }
        guard received.stopped else { throw Invalid("Stop Sharing before exporting the receiver report.") }
        let misses = received.missedPositionsV1
        let render = comparison.phone.packetRender
        let writes = render?.rowsV1 ?? []
        let limit = RelayPacketDispatch.limit
        guard misses.count <= limit, writes.count <= limit,
              Set(misses.map(\.sequence)).count == misses.count else {
            throw Invalid("Oversized trace or duplicate receiver sequence.")
        }
        let skips = UInt64(misses.filter { $0.decision == .skipped }.count)
        let concealed = UInt64(misses.count) - skips
        guard skips <= received.skipped, concealed <= received.concealed,
              received.truncated || (skips == received.skipped && concealed == received.concealed) else {
            throw Invalid("Receiver counts disagree with packet evidence.")
        }
        for w in writes {
            guard (0...480).contains(w.replacedFrames),
                  (0...480).contains(w.consumedFrames ?? 0), (0...480).contains(w.discardedFrames ?? 0),
                  (w.consumedFrames ?? 0) + (w.discardedFrames ?? 0) <= 480,
                  w.replacedFrames == 0 ? [.none, .unknown].contains(w.repair) : w.offer == .queued && ![.none, .unknown].contains(w.repair)
            else { throw Invalid("Invalid render evidence at sequence \(w.sequence).") }
        }
        let bySequence = Dictionary(grouping: writes, by: \.sequence)
        // Use the independent fragment prefix only for adjacent local send
        // spacing. The dispatch evidence continues after this prefix fills.
        let events: [RelayDeliveryTrace.Event] = comparison.mac.deliveryTrace?.events ?? []
        let firsts = events.filter { !$0.isGrant && $0.index == 0 }
        let times = Dictionary(grouping: firsts, by: \.id)
        var verdicts = [String: Int](), copies = [String: Int](), admissions = [String: Int]()
        var lines = ["sequence macState macIntervalUS decision retainedFrames window grant fragmentOffsetsUS eligibleMask probingMask assembly assemblyUS evidence fill offer repair replacedFrames consumedFrames discardedFrames admission"
            .replacingOccurrences(of: " ", with: "\t")]
        func renderFields(_ w: Render?, skipped: Bool) -> [String] {
            if let decision = w?.admission { admissions[decision.rawValue, default: 0] += 1 }
            let repair = w?.repair.rawValue ?? (skipped ? "n/a" : "unknown")
            if !skipped { copies[repair, default: 0] += 1 }
            return [w?.fill.rawValue ?? "-", w?.offer.rawValue ?? "-", repair,
                    w.map { String($0.replacedFrames) } ?? "-", w?.consumedFrames.map(String.init) ?? "-",
                    w?.discardedFrames.map(String.init) ?? "-", w?.admission?.rawValue ?? "-"]
        }
        for m in misses {
            try Self.validate(m)
            let seq = m.sequence
            let sender = sent[seq]
            var interval = "-"
            if let current = times[seq], current.count == 1, let prev = times[seq &- 1], prev.count == 1,
               current[0].interval == prev[0].interval, current[0].microseconds >= prev[0].microseconds {
                interval = String(current[0].microseconds - prev[0].microseconds)
            }
            let evidence = Self.evidence(m, sender: sender)
            verdicts[evidence, default: 0] += 1
            let rows = bySequence[seq] ?? []
            let w = rows.count == 1 && !m.ambiguous && m.decision != .skipped ? rows.first : nil
            let offsets = m.arrivalOffsetsUS.map { $0.map(String.init) ?? "-" }.joined(separator: ",")
            var fields = [String(seq), String(describing: sender), interval, m.decision.rawValue,
                          String(m.retainedFrames), m.window.rawValue, m.grantID.map(String.init) ?? "-",
                          offsets.isEmpty ? "-" : offsets, String(m.eligibleMask), String(m.probingMask)]
            fields += [m.assembly?.rawValue ?? "-", m.assemblyOffsetUS.map(String.init) ?? "-", evidence]
            fields += renderFields(w, skipped: m.decision == .skipped)
            lines.append(fields.joined(separator: "\t"))
        }
        // A ring counts missed writes, while reception counts sequence positions.
        // It can therefore outlive the receiver prefix. Preserve that evidence
        // without treating an uncovered decision as an absent network callback.
        let covered = Set(misses.map(\.sequence))
        let extra = writes.filter { !covered.contains($0.sequence) }
        guard UInt64(extra.count) <= received.concealed - concealed else {
            throw Invalid("More unmatched render writes than unobserved receiver misses.")
        }
        for w in extra {
            var fields = [String(w.sequence), String(describing: sent[w.sequence]), "-", "unknown"]
            fields += Array(repeating: "-", count: 8)
            fields.append("receiverUncovered")
            fields += renderFields(w, skipped: false)
            verdicts["receiverUncovered", default: 0] += 1
            lines.append(fields.joined(separator: "\t"))
        }
        table = lines.joined(separator: "\n")
        func counts(_ values: [String: Int]) -> String {
            values.keys.sorted().map { "\($0)=\(values[$0, default: 0])" }.joined(separator: " ")
        }
        var notes = [
            "Receiver covered \(concealed)/\(received.concealed) concealed and \(skips)/\(received.skipped) skipped positions.",
            "Additional render rows without a receiver decision · \(extra.count)",
            "Evidence · " + counts(verdicts), "Render copies · " + counts(copies)
        ]
        if !admissions.isEmpty { notes.append("Writer admission · " + counts(admissions)) }
        if sent.truncated || received.truncated || render?.truncated == true {
            notes.append("Partial coverage. At least one trace reached its limit or encountered an out-of-range ID.")
        }
        if render == nil || copies["unknown"] != nil { notes.append("Missing or ambiguous render evidence.") }
        notes.append("Offsets use the phone clock. Missing callbacks do not prove network loss.")
        summary = notes.joined(separator: "\n")
    }
}
