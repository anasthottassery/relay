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
    }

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

        for i in b.indices.dropFirst() {
            let previous = b[i - 1], current = b[i]
            guard previous.interval == current.interval else { continue }
            let elapsed = current.microseconds - previous.microseconds
            guard elapsed > 100_000 else { continue }
            guard let p = positions[Key(previous)], let q = positions[Key(current)] else {
                ambiguous += 1
                continue
            }
            guard p < q else { reordered += 1; continue }
            guard q == p + 1, a[p].interval == a[q].interval,
                  Self.consecutive(previous, current) else {
                discontinuous += 1
                continue
            }
            let following = b[(i + 1)...].prefix {
                $0.interval == current.interval && $0.microseconds - current.microseconds <= 5_000
            }
            gaps.append(Gap(previous: previous, returning: current,
                            sourceUS: a[q].microseconds - a[p].microseconds,
                            destinationUS: elapsed, followingWithin5ms: following.count))
        }
    }

    private static func consecutive(_ a: Event, _ b: Event) -> Bool {
        if a.isGrant { return b.id == a.id &+ 1 }
        if a.index + 1 == a.count { return b.id == a.id &+ 1 && b.index == 0 }
        return b.id == a.id && b.count == a.count && b.index == a.index + 1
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
        if let worst = prompt.max(by: { $0.destinationUS < $1.destinationUS }) {
            let ids = [worst.previous, worst.returning].map {
                grants ? String($0.id) : "\($0.id)[\($0.index)]"
            }.joined(separator: " → ")
            let spacing = String(format: "%.3f → %.3f ms", Double(worst.sourceUS) / 1000,
                                 Double(worst.destinationUS) / 1000)
            lines.append("Largest of these delays in arrival spacing · \(ids), source → destination \(spacing), " +
                         "\(worst.followingWithin5ms) more within 5 ms")
        }
        return lines
    }
}
