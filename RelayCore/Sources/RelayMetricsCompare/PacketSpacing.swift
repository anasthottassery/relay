import Foundation
import RelayCore

/// Compare elapsed times between the exact same two observations. No
/// alignment of endpoint clocks, interpolation or inference of packet loss.
struct PacketSpacing {
    typealias Event = RelayDeliveryTrace.Event
    private struct Key: Hashable {
        let id: UInt32
        let index: UInt8
        let count: UInt8
        init(_ e: Event) { id = e.id; index = e.index; count = e.count }
    }

    struct Gap {
        let previous: Event
        let returning: Event
        let sourceUS: UInt32
        let destinationUS: UInt32
        let followingWithin5ms: Int
        let distinctIDs: Int
        let sourceSpanUS: UInt32
        let destinationSpanUS: UInt32
    }

    struct Pair {
        let source: Event
        let destination: Event
    }

    // Contiguous, matched fragment runs. A missing or ambiguous observation
    // ends the run. Replay must never interpolate across a cut.
    private(set) var runs = [[Pair]]()
    private var grantPairs = [(start: Event, end: Event, compressed: Bool)]()
    let grants: Bool
    let clipped: Bool
    let matched: Int
    let received: Int
    let sent: Int
    private(set) var gaps = [Gap]()
    private(set) var ambiguous = 0
    private(set) var discontinuous = 0
    private(set) var reordered = 0

    init(source: RelayDeliveryTrace, destination: RelayDeliveryTrace, grants: Bool) {
        self.grants = grants
        clipped = source.truncated || destination.truncated
        let a = source.events.filter { $0.isGrant == grants }
        let b = destination.events.filter { $0.isGrant == grants }
        sent = a.count
        received = b.count
        // A duplicate in either direction makes that key unsafe to match.
        var positions = [Key: Int]()
        var duplicates = Set<Key>()
        for (i, e) in a.enumerated() {
            if positions.updateValue(i, forKey: Key(e)) != nil { duplicates.insert(Key(e)) }
        }
        var seen = Set<Key>()
        for e in b where !seen.insert(Key(e)).inserted { duplicates.insert(Key(e)) }
        for key in duplicates { positions.removeValue(forKey: key) }
        matched = seen.reduce(0) { $0 + (positions[$1] == nil ? 0 : 1) }

        for i in b.indices {
            let current = b[i]
            let q = positions[Key(current)]
            var startsRun = true
            defer {
                if !grants, let q {
                    if startsRun { runs.append([]) }
                    runs[runs.count - 1].append(Pair(source: a[q], destination: current))
                }
            }
            guard i > 0 else { continue }
            let previous = b[i - 1]
            guard previous.interval == current.interval else { continue }
            let elapsed = current.microseconds - previous.microseconds
            guard let p = positions[Key(previous)], let q else {
                if elapsed > 100_000 { ambiguous += 1 }
                continue
            }
            guard p < q else {
                if elapsed > 100_000 { reordered += 1 }
                continue
            }
            guard q == p + 1, a[p].interval == a[q].interval,
                  Self.consecutive(previous, current) else {
                if elapsed > 100_000 { discontinuous += 1 }
                continue
            }
            startsRun = false
            if grants, (20_001...60_000).contains(a[q].microseconds - a[p].microseconds) {
                grantPairs.append((a[p], a[q], elapsed <= 5_000))
            }
            guard elapsed > 100_000 else { continue }
            // Follow the returning record for one nominal playout tick. Stop
            // at the first unmatched edge. Two halves of one PCM packet alone
            // do not demonstrate that several packets arrived in a burst.
            var end = i
            var ids = 1
            while end + 1 < b.count {
                let next = b[end + 1]
                let offset = end + 1 - i
                guard next.interval == current.interval,
                      next.microseconds - current.microseconds <= 5_000,
                      Self.consecutive(b[end], next),
                      positions[Key(next)] == q + offset,
                      a[q + offset].interval == a[q].interval else { break }
                if next.id != b[end].id { ids += 1 }
                end += 1
            }
            let sourceSpan = a[q + (end - i)].microseconds - a[q].microseconds
            gaps.append(Gap(previous: previous, returning: current,
                            sourceUS: a[q].microseconds - a[p].microseconds,
                            destinationUS: elapsed, followingWithin5ms: end - i,
                            distinctIDs: ids, sourceSpanUS: sourceSpan,
                            destinationSpanUS: b[end].microseconds - current.microseconds))
        }
    }

    private static func consecutive(_ a: Event, _ b: Event) -> Bool {
        if a.isGrant { return b.id == a.id &+ 1 }
        if a.index + 1 == a.count { return b.id == a.id &+ 1 && b.index == 0 }
        return b.id == a.id && b.count == a.count && b.index == a.index + 1
    }

    struct GrantOverlap {
        var gaps = 0, covered = 0, batched = 0
        var inside = 0, compressedInside = 0, outside = 0, compressedOutside = 0, touching = 0

        var summary: [String] {
            ["Audio gaps with eligible grant pairs · \(covered) of \(gaps), \(batched) with a compressed pair",
             "Grant spacing >20 to 60 ms on phone, ≤5 ms on Mac · \(compressedInside) of \(inside) inside, " +
                "\(compressedOutside) of \(outside) outside, \(touching) touching an edge excluded"]
        }
    }

    // Classify using the phone clock alone. Only the receive spacing of the
    // same two grants comes from the Mac. The phone intervals are disjoint.
    func grantOverlap(with returns: PacketSpacing) -> GrantOverlap {
        let selected = gaps.filter { $0.sourceUS <= 20_000 }
        var result = GrantOverlap(gaps: selected.count)
        var i = 0, lastCovered: Int?, lastBatch: Int?
        // Neighboring IDs can still be reordered as a group on the way back.
        for pair in returns.grantPairs.sorted(by: { $0.start.microseconds < $1.start.microseconds }) {
            while i < selected.count && selected[i].returning.microseconds < pair.start.microseconds { i += 1 }
            guard i < selected.count, selected[i].previous.microseconds <= pair.end.microseconds else {
                result.outside += 1
                if pair.compressed { result.compressedOutside += 1 }
                continue
            }
            let gap = selected[i]
            guard gap.previous.interval == pair.start.interval,
                  gap.previous.microseconds < pair.start.microseconds,
                  pair.end.microseconds < gap.returning.microseconds else {
                result.touching += 1
                continue
            }
            if lastCovered != i {
                result.covered += 1
                lastCovered = i
            }
            result.inside += 1
            if pair.compressed {
                result.compressedInside += 1
                if lastBatch != i {
                    result.batched += 1
                    lastBatch = i
                }
            }
        }
        return result
    }

    var summary: [String] {
        let name = grants ? "Grants iPhone → Mac" : "Fragments Mac → iPhone"
        let threshold: UInt32 = grants ? 60_000 : 20_000
        let prompt = gaps.filter { $0.sourceUS <= threshold }
        var lines = [
            "\(name) · \(sent) source, \(received) destination, \(matched) unique matches" +
                (clipped ? " (truncated prefix)" : ""),
            "Adjacent pairs with destination spacing >100 ms · \(gaps.count), " +
                "\(prompt.count) spaced ≤\(threshold / 1000) ms at source",
            "Excluded gaps · \(ambiguous) missing or ambiguous, \(discontinuous) discontinuous, \(reordered) reversed"
        ]
        let bursts = prompt.filter { $0.distinctIDs > 1 }
        let compressed = bursts.filter { $0.sourceSpanUS > 20_000 }
        lines.append("Within 5 ms of return · \(bursts.count) with multiple consecutive IDs, " +
                     "\(compressed.count) spanning >20 ms at source")
        if let largest = bursts.max(by: { $0.sourceSpanUS < $1.sourceSpanUS }) {
            let times = String(format: "%.3f → %.3f ms", Double(largest.sourceSpanUS) / 1000,
                               Double(largest.destinationSpanUS) / 1000)
            lines.append("Largest source span · \(largest.distinctIDs) IDs, \(times)")
        }
        if let worst = prompt.max(by: { $0.destinationUS < $1.destinationUS }) {
            let ids = [worst.previous, worst.returning].map {
                grants ? String($0.id) : "\($0.id)[\($0.index)]"
            }.joined(separator: " → ")
            let spacing = String(format: "%.3f → %.3f ms", Double(worst.sourceUS) / 1000,
                                 Double(worst.destinationUS) / 1000)
            lines.append("Largest qualifying arrival gap · \(ids), source → destination \(spacing), " +
                         "\(worst.followingWithin5ms) more within 5 ms")
        }
        return lines
    }
}
