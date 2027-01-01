import RelayCore

/// Compare the elapsed time since the last pre-gap grant at each end.
/// Follow only the continuous return burst. No clock origins are shared.
struct GrantDelivery {
    struct Burst {
        let previous: UInt32
        let first: UInt32
        let last: UInt32
        let issueSpanUS: UInt32
        let receiptSpanUS: UInt32
        let growthUS: Int64
        let beyondLimit: Int
    }

    let bursts: [Burst]
    let clipped: Bool
    let matched: Int
    let limitMS: UInt32

    init(phone: RelayDeliveryTrace, mac: RelayDeliveryTrace, limitMS: UInt32) {
        self.limitMS = limitMS
        let spacing = PacketSpacing(source: phone, destination: mac, grants: true)
        matched = spacing.matched
        clipped = spacing.clipped
        var results = [Burst]()
        for run in spacing.runs {
            for i in run.indices.dropFirst() {
                let before = run[i - 1], first = run[i]
                guard first.destination.microseconds - before.destination.microseconds > 100_000,
                      first.source.microseconds - before.source.microseconds <= 60_000 else { continue }
                func growth(_ pair: PacketSpacing.Pair) -> Int64 {
                    Int64(pair.destination.microseconds - before.destination.microseconds)
                        - Int64(pair.source.microseconds - before.source.microseconds)
                }
                let window = run[i...].prefix {
                    $0.destination.microseconds - first.destination.microseconds <= 5_000
                }
                guard let last = window.last else { continue }
                results.append(Burst(previous: before.source.id, first: first.source.id, last: last.source.id,
                    issueSpanUS: last.source.microseconds - first.source.microseconds,
                    receiptSpanUS: last.destination.microseconds - first.destination.microseconds,
                    growthUS: growth(first),
                    beyondLimit: window.filter { growth($0) > Int64(limitMS) * 1_000 }.count))
            }
        }
        bursts = results
    }

    var summary: String {
        var lines = [
            "Ordinary grants · \(matched) matched" + (clipped ? " (bounded prefix)" : ""),
            "Mac gaps >100 ms after ≤60 ms issue spacing · \(bursts.count)",
            "Spacing growth >\(limitMS) ms in first 5 ms after return · " +
                "grants=\(bursts.reduce(0) { $0 + $1.beyondLimit }), gaps=\(bursts.filter { $0.beyondLimit > 0 }.count)"
        ]
        if let b = bursts.max(by: { $0.growthUS < $1.growthUS }) {
            lines.append("Largest initial growth · \(b.previous) → \(b.first) (+\(b.growthUS) µs)")
            lines.append("Returning IDs \(b.first)…\(b.last) · issued over \(b.issueSpanUS) µs, " +
                         "accepted over \(b.receiptSpanUS) µs, \(b.beyondLimit) above the limit")
        }
        lines.append("Growth relative to the pre-gap grant assumes stable clock rates. No absolute age or rejection inferred.")
        return lines.joined(separator: "\n")
    }
}
