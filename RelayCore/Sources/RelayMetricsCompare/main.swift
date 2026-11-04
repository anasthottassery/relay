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

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: relay-metrics-compare <baseline.json> <current.json>\n", stderr)
    exit(64)
}

do {
    let baseline = try loadReport(at: CommandLine.arguments[1])
    let current = try loadReport(at: CommandLine.arguments[2])

    guard baseline.snapshot.endpoint == current.snapshot.endpoint else {
        fputs("Reports must describe the same endpoint role.\n", stderr)
        exit(2)
    }

    print("Relay metrics comparison — \(current.snapshot.endpoint.rawValue)")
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
    printDelta("Packet decode failures", baseline: baseline.snapshot.counters.packetDecodeFailures, current: current.snapshot.counters.packetDecodeFailures)
    printDelta("Control decode failures", baseline: baseline.snapshot.counters.controlDecodeFailures, current: current.snapshot.counters.controlDecodeFailures)
    printDelta("Sequence discontinuities", baseline: baseline.snapshot.counters.sequenceDiscontinuities, current: current.snapshot.counters.sequenceDiscontinuities)
    printDelta("Missing audio sequence values", baseline: baseline.snapshot.counters.missingAudioSequences, current: current.snapshot.counters.missingAudioSequences)
    printDelta("Audio schedule failures", baseline: baseline.snapshot.counters.audioScheduleFailures, current: current.snapshot.counters.audioScheduleFailures)
    printDelta("Connection failures", baseline: baseline.snapshot.counters.connectionFailures, current: current.snapshot.counters.connectionFailures)
    printDelta("Receive failures", baseline: baseline.snapshot.counters.receiveFailures, current: current.snapshot.counters.receiveFailures)
    printDelta("Send failures", baseline: baseline.snapshot.counters.sendFailures, current: current.snapshot.counters.sendFailures)
    printDelta("RTT timeouts", baseline: baseline.snapshot.counters.roundTripTimeouts, current: current.snapshot.counters.roundTripTimeouts)
    print("Note: this tool reports differences; it does not apply unapproved performance thresholds.")
} catch {
    fputs("Could not compare metrics reports: \(error)\n", stderr)
    exit(1)
}
