import Foundation
import RelayCore
import Darwin

private func loadReport(at path: String) throws -> RelayMetricsReport {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(RelayMetricsReport.self, from: data)
}

private func formatRate(_ value: Double) -> String {
    String(format: "%.1f B/s", value)
}

private func formatMilliseconds(_ value: Double?) -> String {
    guard let value else { return "n/a" }
    return String(format: "%.2f ms", value)
}

private func printDelta(_ label: String, baseline: UInt64, current: UInt64) {
    let delta = Int64(clamping: current) - Int64(clamping: baseline)
    print("\(label): baseline \(baseline), current \(current), delta \(delta)")
}

private func averageOccupancyFrames(_ playback: RelayPlaybackMetrics?) -> Double? {
    guard let playback, playback.occupancySamples > 0 else { return nil }
    return Double(playback.totalOccupancyFrames) / Double(playback.occupancySamples)
}

if let command = CommandLine.arguments.dropFirst().first, ["--media-timing", "--freshness", "--packet-journeys", "--delivery-batches", "--isolate-delivery", "--grant-delivery", "--replay-spacing", "--replay-scheduling"].contains(command) {
    guard CommandLine.arguments.count == 4 else {
        fputs("Usage: relay-metrics-compare --media-timing|--freshness|--packet-journeys|--delivery-batches|--isolate-delivery|--grant-delivery|--replay-spacing|--replay-scheduling phone.json mac.json|mac.ndjson\n", stderr)
        exit(64)
    }
    do {
        let phone = try loadReport(at: CommandLine.arguments[2])
        let mac = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
        let comparison = try MediaTimingComparison(phoneReport: phone, macData: mac)
        if command == "--media-timing" {
            print(comparison.summary)
        } else if command == "--grant-delivery" {
            guard phone.context["mediaFreshness"] == "v2 receiver grants",
                  let limit = UInt32(phone.context["mediaGrantLimitMilliseconds"] ?? ""), limit > 0,
                  let p = comparison.phone.deliveryTrace, let m = comparison.mac.deliveryTrace else {
                throw MediaTimingComparison.Invalid("Expected Debug grant traces and a recorded grant limit.")
            }
            let grants = GrantDelivery(phone: p, mac: m, limitMS: limit)
            guard grants.matched >= 2 else { throw MediaTimingComparison.Invalid("Insufficient matched grants.") }
            print(grants.summary)
        } else if command == "--isolate-delivery" {
            print(try comparison.isolationSummary())
        } else if command == "--delivery-batches" {
            guard phone.context["mediaWirePCM"] == "s16le", phone.context["channelCopy"] == "disabled",
                  let a = comparison.mac.deliveryTrace, let b = comparison.phone.deliveryTrace else {
                throw MediaTimingComparison.Invalid("Use matching ordinary Compact Wi-Fi Debug traces.")
            }
            let batches = try DeliveryBatches(PacketSpacing(source: a, destination: b, grants: false))
            print(batches.summary(phone: comparison.phone))
        } else if command == "--packet-journeys" {
            let journeys = try PacketJourneys(comparison)
            fputs(journeys.summary + "\n", stderr)
            print(journeys.table)
        } else if command == "--freshness" {
            guard phone.context["mediaFreshness"] == "v2 receiver grants" else {
                throw MediaTimingComparison.Invalid("Expected a receiver-grant stream.")
            }
            print(try comparison.freshnessSummary())
        } else {
            let replay = try PacketReplay(comparison: comparison, context: phone.context)
            print(try command == "--replay-spacing" ? replay.summary() : replay.schedulingSummary())
        }
        exit(0)
    } catch {
        fputs("Could not pair media timings: \(error)\n", stderr)
        exit(1)
    }
}

if CommandLine.arguments.dropFirst().first == "--video-baab" {
    guard CommandLine.arguments.count == 6 else {
        fputs("Usage: relay-metrics-compare --video-baab B1.json A1.json A2.json B2.json\n", stderr)
        exit(64)
    }
    do {
        let reports = try CommandLine.arguments.dropFirst(2).map { try loadReport(at: $0) }
        try VideoComparison(reports).display()
        exit(0)
    } catch {
        fputs("Could not compare Video sync reports: \(error)\n", stderr)
        exit(1)
    }
}

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: relay-metrics-compare <baseline.json> <current.json>\n", stderr)
    exit(64)
}

do {
    let baseline = try loadReport(at: CommandLine.arguments[1])
    let current = try loadReport(at: CommandLine.arguments[2])

    guard baseline.snapshot.endpoint.deviceRole == current.snapshot.endpoint.deviceRole else {
        fputs("Reports must describe the same endpoint role.\n", stderr)
        exit(2)
    }

    print("Relay metrics comparison — \(current.snapshot.endpoint.deviceRole.rawValue) device")
    print("Baseline run: \(baseline.snapshot.runID.uuidString)")
    print("Current run:  \(current.snapshot.runID.uuidString)")
    print(String(format: "Duration: baseline %.2f s, current %.2f s",
                 baseline.snapshot.durationSeconds,
                 current.snapshot.durationSeconds))

    for key in ["transport", "audioFormat", "osVersion"] {
        let baselineValue = baseline.context[key] ?? "unspecified"
        let currentValue = current.context[key] ?? "unspecified"
        if baselineValue != currentValue {
            print("WARNING: \(key) changed: \(baselineValue) → \(currentValue)")
        }
    }

    print("Framed send throughput: baseline \(formatRate(baseline.snapshot.sentFramedBytesPerSecond)), current \(formatRate(current.snapshot.sentFramedBytesPerSecond))")
    print("Transport receive throughput: baseline \(formatRate(baseline.snapshot.receivedTransportBytesPerSecond)), current \(formatRate(current.snapshot.receivedTransportBytesPerSecond))")
    print("Average RTT: baseline \(formatMilliseconds(baseline.snapshot.averageRoundTripTimeMilliseconds)), current \(formatMilliseconds(current.snapshot.averageRoundTripTimeMilliseconds))")
    printDelta(
        "Sent audio packets",
        baseline: baseline.snapshot.counters.sentAudioPackets,
        current: current.snapshot.counters.sentAudioPackets
    )
    printDelta(
        "Received audio packets",
        baseline: baseline.snapshot.counters.receivedAudioPackets,
        current: current.snapshot.counters.receivedAudioPackets
    )
    printDelta("Packet decode failures", baseline: baseline.snapshot.counters.packetDecodeFailures, current: current.snapshot.counters.packetDecodeFailures)
    printDelta("Control decode failures", baseline: baseline.snapshot.counters.controlDecodeFailures, current: current.snapshot.counters.controlDecodeFailures)
    printDelta("Sequence discontinuities", baseline: baseline.snapshot.counters.sequenceDiscontinuities, current: current.snapshot.counters.sequenceDiscontinuities)
    printDelta("Missing audio sequence values", baseline: baseline.snapshot.counters.missingAudioSequences, current: current.snapshot.counters.missingAudioSequences)
    printDelta("Audio schedule failures", baseline: baseline.snapshot.counters.audioScheduleFailures, current: current.snapshot.counters.audioScheduleFailures)
    printDelta("Connection failures", baseline: baseline.snapshot.counters.connectionFailures, current: current.snapshot.counters.connectionFailures)
    printDelta("Receive failures", baseline: baseline.snapshot.counters.receiveFailures, current: current.snapshot.counters.receiveFailures)
    printDelta("Send failures", baseline: baseline.snapshot.counters.sendFailures, current: current.snapshot.counters.sendFailures)
    printDelta("RTT timeouts", baseline: baseline.snapshot.counters.roundTripTimeouts, current: current.snapshot.counters.roundTripTimeouts)
    if let baselinePlayback = baseline.snapshot.counters.playbackBuffer,
       let currentPlayback = current.snapshot.counters.playbackBuffer {
        printDelta("Playback underruns", baseline: baselinePlayback.underruns, current: currentPlayback.underruns)
        printDelta("Playback overflow chunks", baseline: baselinePlayback.overflowChunks, current: currentPlayback.overflowChunks)
        printDelta("Playback overflow frames", baseline: baselinePlayback.overflowFrames, current: currentPlayback.overflowFrames)
        print("Playback target frames: baseline \(baselinePlayback.currentTargetFrames), current \(currentPlayback.currentTargetFrames)")
        print("Playback occupancy sample-average frames: baseline \(averageOccupancyFrames(baselinePlayback).map { String(format: "%.1f", $0) } ?? "n/a"), current \(averageOccupancyFrames(currentPlayback).map { String(format: "%.1f", $0) } ?? "n/a")")
    } else {
        print("Playback-buffer comparison: one or both reports have no P6 playback metrics.")
    }
    print("Note: this tool reports differences; it does not apply unapproved performance thresholds.")
} catch {
    fputs("Could not compare metrics reports: \(error)\n", stderr)
    exit(1)
}
