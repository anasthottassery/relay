import RelayCore

/// Work on PacketSpacing's unambiguous, consecutive runs only. Both endpoints
/// have independent clocks. No subtraction across endpoints is meaningful.
struct DeliveryBatches {
    struct Window {
        let previous: UInt32
        let returning: UInt32
        let firstIndex: UInt8
        let waitUS: UInt32
        let submittedUS: UInt32
        let callbacksUS: UInt32
        let finalParts: [UInt32]

        var split: Bool { previous == returning }
        var compressed: Bool { submittedUS > 20_000 && finalParts.count >= 2 }
    }

    let windows: [Window]
    let matchedFinals: Set<UInt32>
    let clipped: Bool

    init(_ spacing: PacketSpacing) throws {
        guard !spacing.grants, spacing.matched > 0,
              spacing.runs.joined().allSatisfy({ $0.source.count == 2 }) else {
            throw MediaTimingComparison.Invalid("Expected matched two-part compact audio fragments.")
        }
        clipped = spacing.clipped
        var result = [Window]()
        var finals = Set<UInt32>()
        for run in spacing.runs {
            for i in run.indices {
                let head = run[i]
                if head.destination.index == 1 { finals.insert(head.destination.id) }
                guard i > 0 else { continue }
                let previous = run[i - 1]
                let wait = head.destination.microseconds - previous.destination.microseconds
                guard wait > 100_000, head.source.microseconds - previous.source.microseconds <= 20_000 else {
                    continue
                }
                // Never slide the endpoint forward with each new callback.
                var end = i
                while end + 1 < run.count,
                      run[end + 1].destination.microseconds - head.destination.microseconds <= 20_000 {
                    end += 1
                }
                let ids = run[i...end].compactMap { $0.destination.index == 1 ? $0.destination.id : nil }
                result.append(Window(previous: previous.destination.id, returning: head.destination.id,
                    firstIndex: head.destination.index, waitUS: wait,
                    submittedUS: run[end].source.microseconds - head.source.microseconds,
                    callbacksUS: run[end].destination.microseconds - head.destination.microseconds,
                    finalParts: ids))
            }
        }
        windows = result
        matchedFinals = finals
    }

    func summary(phone: RelayMediaStreamReport) -> String {
        let compressed = windows.filter(\.compressed)
        let six = compressed.filter { $0.finalParts.count >= 6 }
        var lines = [
            "Compact stereo · \(matchedFinals.count) unique matched final fragments" + (clipped ? " (trace prefix)" : ""),
            "Phone gaps >100 ms with Mac spacing ≤20 ms · \(windows.count), split within a packet · \(windows.filter(\.split).count)",
            "First 20 ms after return · \(compressed.count) windows spanning >20 ms at source with multiple final fragments",
            "Of these, \(six.count) included at least six final fragments."
        ]
        if let trace = phone.packetReception, trace.stopped {
            let late = Set(trace.missedPositionsV1.filter { !$0.ambiguous && $0.assembly == .late }.map(\.sequence))
            let covered = late.intersection(matchedFinals)
            let inside = covered.intersection(compressed.flatMap(\.finalParts))
            lines.append("Late assemblies with matched final fragments · \(covered.count) of \(late.count), \(inside.count) inside compressed windows")
        } else {
            lines.append("Late assembly overlap unavailable without a stopped packet trace.")
        }
        lines.append("return [part] | preceding gap µs | Mac span µs | phone span µs | final fragments | compressed")
        for w in windows {
            lines.append("\(w.returning) [\(w.firstIndex)] | \(w.waitUS) | \(w.submittedUS) | \(w.callbacksUS) | \(w.finalParts.count) | \(w.compressed)")
        }
        lines.append("Callback spacing includes local scheduling. A final fragment alone does not establish a repair.")
        return lines.joined(separator: "\n")
    }
}
