import Foundation
import RelayCore

/// One receiver per trial, in chronological B A A B order.
/// Never pool the two pairs. A change in the radio path can dominate either pair.
struct VideoComparison {
    struct Invalid: Error, CustomStringConvertible {
        let description: String
        init(_ reason: String) { description = reason }
    }

    struct Trial {
        let slots, steady: UInt64
        let rates: [Double]

        init(_ report: RelayMetricsReport, index: Int) throws {
            let context = report.context
            let counters = report.snapshot.counters
            func count(_ key: String) throws -> UInt64 {
                guard let value = context[key].flatMap(UInt64.init) else {
                    throw Invalid("Trial \(index) needs a valid \(key).")
                }
                return value
            }
            guard report.schemaVersion == RelayMetricsReport.currentSchemaVersion,
                  report.snapshot.endpoint == .iosEndpoint,
                  context["playbackPriority"] == "video", context["activePlayoutIntervals"] == "1",
                  let playback = counters.playbackBuffer, let events = counters.mediaEvents,
                  events["renderedFrames", default: 0] > 0 else {
                throw Invalid("Trial \(index) needs a single active iOS Video sync stream with render data.")
            }
            slots = try count("streamPlayoutPackets")
            steady = try count("postWarmupPlayoutPackets")
            let concealed = try count("streamConcealedPackets")
            let partial = try count("partialPlayoutPackets")
            let bursts = try count("postWarmupWholeRuns6Plus")
            let wholeRepairs = events["repairedWholePackets", default: 0]
            let partialRepairs = events["repairedPartialPackets", default: 0]
            let tails = events["repairedTailPackets", default: 0]
            guard steady > 0, steady <= slots, bursts <= steady / 6,
                  counters.pipelineTimings?["audioPlaybackEnqueue"]?.sampleCount == slots,
                  events["concealedPackets", default: 0] == concealed,
                  concealed <= slots, partial <= concealed, partialRepairs <= partial,
                  wholeRepairs <= concealed - partial, tails <= concealed - partial - wholeRepairs,
                  bursts <= (concealed - partial) / 6 else {
                throw Invalid("Trial \(index) has inconsistent stream and run totals or no post-warmup data.")
            }
            // A 60 ms empty run is counted at handoff. Repairs cover the entire stream.
            func rate(_ value: UInt64, _ denominator: UInt64) -> Double {
                Double(value) * 10_000 / Double(denominator)
            }
            // A restored tail moves one empty slot into partial. Predictions
            // alone never count as source audio, even when they sound smooth.
            rates = [rate(concealed - partial - wholeRepairs - tails, slots),
                     rate(partial - partialRepairs + tails, slots), rate(playback.underruns, slots),
                     rate(events["backlogRecoveries", default: 0], slots), rate(bursts, steady)]
        }
    }

    let labels: [String]
    let trials: [Trial]

    init(_ reports: [RelayMetricsReport]) throws {
        guard reports.count == 4 else { throw Invalid("Supply four reports in B A A B order.") }
        let sessions = reports.compactMap { $0.context["peerSessionID"].flatMap(UUID.init(uuidString:)) }
        guard Set(reports.map(\.snapshot.runID)).count == 4, Set(sessions).count == 4,
              zip(reports, reports.dropFirst()).allSatisfy({ $0.snapshot.startedAt < $1.snapshot.startedAt }) else {
            throw Invalid("Use four distinct runs and peer sessions in chronological order.")
        }
        let builds = reports.compactMap { $0.context["implementationID"] }
        guard builds.count == 4, builds.allSatisfy({ !$0.isEmpty }),
              builds[0] == builds[3], builds[1] == builds[2], builds[0] != builds[1] else {
            throw Invalid("Expected two distinct receiver builds in B A A B order.")
        }
        // The same Float32 renderer can receive two very different wire loads.
        // Exports predating compact negotiation could only contain Float32.
        let wire = reports.map { $0.context["mediaWirePCM"] ?? "f32le" }
        guard ["f32le", "s16le"].contains(wire[0]), Set(wire).count == 1 else {
            throw Invalid("Unknown or changed mediaWirePCM. Compare one wire format at a time.")
        }
        let copy = reports.map { $0.context["channelCopy"] ?? "disabled" }
        guard ["disabled", "enabled"].contains(copy[0]), Set(copy).count == 1 else {
            throw Invalid("Changed channel-copy policy. Check the sender launch settings.")
        }
        for key in ["osVersion", "iosReceiveAudioFormat", "mediaTransport", "mediaFreshness",
                    "mediaGrantLimitMilliseconds", "mediaServiceClass", "sessionOutputType",
                    "sessionIOBufferMilliseconds", "deadlineInitialTargetMilliseconds",
                    "deadlineMaximumTargetMilliseconds", "renderFirstPrimeFrames"] {
            guard let value = reports[0].context[key], !value.isEmpty,
                  reports.allSatisfy({ $0.context[key] == value }) else {
                throw Invalid("Missing or changed \(key). Inspect the reports separately.")
            }
        }
        labels = builds
        trials = try reports.enumerated().map { try Trial($0.element, index: $0.offset + 1) }
    }

    var deltas: [[Double]] {
        [(0, 1), (3, 2)].map { b, a in zip(trials[b].rates, trials[a].rates).map(-) }
    }

    func display() {
        print("A = \(labels[1])    B = \(labels[0])")
        print("Rates per 10,000 slots. Only the last column excludes warmup.")
        print("Trial\tSlots\tSteady\tWhole\tPartial\tUnderruns\tRecoveries\t6+ runs before repair")
        func row(_ values: [Double]) -> String {
            values.map { String(format: "%.2f", $0) }.joined(separator: "\t")
        }
        for (index, trial) in trials.enumerated() {
            print("\(index + 1)\(["B", "A", "A", "B"][index])\t\(trial.slots)\t\(trial.steady)\t\(row(trial.rates))")
        }
        for (index, pair) in deltas.enumerated() {
            print("Pair \(index + 1) B minus A\t\(row(pair))")
        }
        print("Check the band, Mac build and sender scheduling, clip, duration, screen state and lip sync separately.")
    }
}
