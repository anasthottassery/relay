import Foundation

public enum RelayMetricsEndpoint: String, Codable, Sendable {
    case iosSender
    case macReceiver
}

/// Explicit counters for one Relay endpoint session.
///
/// Send byte counts include only messages whose Network.framework
/// `contentProcessed` completion succeeded. They are application-level bytes,
/// not physical Wi-Fi bytes or proof that the peer decoded the message.
public struct RelayMetricsCounters: Codable, Equatable, Sendable {
    public fileprivate(set) var sentPackets: UInt64 = 0
    public fileprivate(set) var sentAudioPackets: UInt64 = 0
    public fileprivate(set) var sentControlPackets: UInt64 = 0
    public fileprivate(set) var sentAudioPayloadBytes: UInt64 = 0
    public fileprivate(set) var sentControlPayloadBytes: UInt64 = 0
    public fileprivate(set) var sentEncodedPacketBytes: UInt64 = 0
    public fileprivate(set) var sentFramedBytes: UInt64 = 0
    public fileprivate(set) var sendFailures: UInt64 = 0

    public fileprivate(set) var receivedTransportBytes: UInt64 = 0
    public fileprivate(set) var receiveFailures: UInt64 = 0
    public fileprivate(set) var connectionFailures: UInt64 = 0
    public fileprivate(set) var receivedPackets: UInt64 = 0
    public fileprivate(set) var receivedAudioPackets: UInt64 = 0
    public fileprivate(set) var receivedControlPackets: UInt64 = 0
    public fileprivate(set) var receivedAudioPayloadBytes: UInt64 = 0
    public fileprivate(set) var receivedControlPayloadBytes: UInt64 = 0
    public fileprivate(set) var packetDecodeFailures: UInt64 = 0
    public fileprivate(set) var controlDecodeFailures: UInt64 = 0
    public fileprivate(set) var audioBuffersScheduled: UInt64 = 0
    public fileprivate(set) var audioFramesScheduled: UInt64 = 0
    public fileprivate(set) var audioScheduleFailures: UInt64 = 0

    public fileprivate(set) var sequenceDiscontinuities: UInt64 = 0
    public fileprivate(set) var missingAudioSequences: UInt64 = 0

    public fileprivate(set) var roundTripTimeSamples: UInt64 = 0
    public fileprivate(set) var roundTripTimeTotalNanoseconds: UInt64 = 0
    public fileprivate(set) var roundTripTimeMinimumNanoseconds: UInt64?
    public fileprivate(set) var roundTripTimeMaximumNanoseconds: UInt64?
    public fileprivate(set) var roundTripTimeouts: UInt64 = 0
}

public struct RelayMetricsSnapshot: Codable, Equatable, Sendable {
    public let runID: UUID
    public let endpoint: RelayMetricsEndpoint
    public let startedAt: Date
    public let durationSeconds: Double
    public let counters: RelayMetricsCounters

    public var sentFramedBytesPerSecond: Double {
        guard durationSeconds > 0 else { return 0 }
        return Double(counters.sentFramedBytes) / durationSeconds
    }

    public var receivedTransportBytesPerSecond: Double {
        guard durationSeconds > 0 else { return 0 }
        return Double(counters.receivedTransportBytes) / durationSeconds
    }

    public var averageRoundTripTimeMilliseconds: Double? {
        guard counters.roundTripTimeSamples > 0 else { return nil }
        return Double(counters.roundTripTimeTotalNanoseconds)
            / Double(counters.roundTripTimeSamples)
            / 1_000_000
    }
}

/// JSON-serializable result for one endpoint's session or repeatable test run.
public struct RelayMetricsReport: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let context: [String: String]
    public let snapshot: RelayMetricsSnapshot

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func writeJSON(to url: URL) throws {
        try jsonData().write(to: url, options: .atomic)
    }
}

/// Thread-safe collector for non-real-time transport and protocol callbacks.
/// Never call its methods from an audio render/capture callback: NSLock can wait.
public final class RelayMetricsCollector: @unchecked Sendable {
    private let endpoint: RelayMetricsEndpoint
    private let lock = NSLock()

    private var runID = UUID()
    private var startedAt = Date()
    private var startedUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
    private var counters = RelayMetricsCounters()

    public init(endpoint: RelayMetricsEndpoint) {
        self.endpoint = endpoint
    }

    /// Starts a fresh measurement interval after a new peer session is ready.
    public func beginRun() {
        lock.lock()
        defer { lock.unlock() }

        runID = UUID()
        startedAt = Date()
        startedUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
        counters = RelayMetricsCounters()
    }

    public func recordSendCompleted(
        type: RelayPacket.PacketType,
        payloadBytes: Int,
        encodedPacketBytes: Int,
        framedBytes: Int
    ) {
        lock.lock()
        defer { lock.unlock() }

        add(1, to: &counters.sentPackets)
        switch type {
        case .audio:
            add(1, to: &counters.sentAudioPackets)
            add(byteCount(payloadBytes), to: &counters.sentAudioPayloadBytes)
        case .control:
            add(1, to: &counters.sentControlPackets)
            add(byteCount(payloadBytes), to: &counters.sentControlPayloadBytes)
        }
        add(byteCount(encodedPacketBytes), to: &counters.sentEncodedPacketBytes)
        add(byteCount(framedBytes), to: &counters.sentFramedBytes)
    }

    public func recordSendFailure() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.sendFailures)
    }

    /// Counts raw bytes handed to Relay's stream decoder by Network.framework.
    public func recordTransportBytesReceived(_ bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        add(byteCount(bytes), to: &counters.receivedTransportBytes)
    }

    public func recordReceiveFailure() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.receiveFailures)
    }

    public func recordConnectionFailure() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.connectionFailures)
    }

    /// Counts a packet only after the Relay envelope has decoded successfully.
    public func recordPacketDecoded(type: RelayPacket.PacketType, payloadBytes: Int) {
        lock.lock()
        defer { lock.unlock() }

        add(1, to: &counters.receivedPackets)
        switch type {
        case .audio:
            add(1, to: &counters.receivedAudioPackets)
            add(byteCount(payloadBytes), to: &counters.receivedAudioPayloadBytes)
        case .control:
            add(1, to: &counters.receivedControlPackets)
            add(byteCount(payloadBytes), to: &counters.receivedControlPayloadBytes)
        }
    }

    public func recordPacketDecodeFailure() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.packetDecodeFailures)
    }

    public func recordControlDecodeFailure() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.controlDecodeFailures)
    }

    /// Counts audio frames handed to AVAudioPlayerNode, not frames heard by the user.
    public func recordAudioBufferScheduled(frameCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.audioBuffersScheduled)
        add(byteCount(frameCount), to: &counters.audioFramesScheduled)
    }

    public func recordAudioScheduleFailure() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.audioScheduleFailures)
    }

    /// Records any sequence discontinuity and, separately, an inferred forward gap.
    public func recordSequenceDiscontinuity(missingCount: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.sequenceDiscontinuities)
        add(UInt64(missingCount), to: &counters.missingAudioSequences)
    }

    public func recordRoundTripTime(nanoseconds: UInt64) {
        lock.lock()
        defer { lock.unlock() }

        add(1, to: &counters.roundTripTimeSamples)
        add(nanoseconds, to: &counters.roundTripTimeTotalNanoseconds)
        counters.roundTripTimeMinimumNanoseconds = min(
            counters.roundTripTimeMinimumNanoseconds ?? nanoseconds,
            nanoseconds
        )
        counters.roundTripTimeMaximumNanoseconds = max(
            counters.roundTripTimeMaximumNanoseconds ?? nanoseconds,
            nanoseconds
        )
    }

    public func recordRoundTripTimeout() {
        lock.lock()
        defer { lock.unlock() }
        add(1, to: &counters.roundTripTimeouts)
    }

    public func snapshot() -> RelayMetricsSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now >= startedUptimeNanoseconds
            ? now - startedUptimeNanoseconds
            : 0

        return RelayMetricsSnapshot(
            runID: runID,
            endpoint: endpoint,
            startedAt: startedAt,
            durationSeconds: Double(elapsed) / 1_000_000_000,
            counters: counters
        )
    }

    public func makeReport(context: [String: String] = [:]) -> RelayMetricsReport {
        RelayMetricsReport(
            schemaVersion: RelayMetricsReport.currentSchemaVersion,
            context: context,
            snapshot: snapshot()
        )
    }

    private func byteCount(_ value: Int) -> UInt64 {
        UInt64(clamping: value)
    }

    private func add(_ value: UInt64, to counter: inout UInt64) {
        let (sum, overflow) = counter.addingReportingOverflow(value)
        counter = overflow ? .max : sum
    }
}
