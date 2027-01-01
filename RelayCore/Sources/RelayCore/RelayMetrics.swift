import Foundation

public enum RelayMetricsEndpoint: String, Codable, Sendable {
    case iosEndpoint
    case macEndpoint
    /// Legacy values retained so existing P3/P6 JSON reports still decode.
    case iosSender
    case macReceiver

    public var deviceRole: RelayMetricsDeviceRole {
        switch self {
        case .iosEndpoint, .iosSender: .ios
        case .macEndpoint, .macReceiver: .mac
        }
    }
}

public enum RelayMetricsDeviceRole: String, Sendable {
    case ios
    case mac
}

/// Playback-buffer measurements are optional so reports written before P6 remain
/// decodable. Occupancy is pending application frames plus frames scheduled in
/// AVAudioPlayerNode that have not yet reported rendered completion.
public struct RelayPlaybackMetrics: Codable, Equatable, Sendable {
    public fileprivate(set) var currentOccupancyFrames: UInt64 = 0
    public fileprivate(set) var minimumOccupancyFrames: UInt64?
    public fileprivate(set) var maximumOccupancyFrames: UInt64?
    public fileprivate(set) var totalOccupancyFrames: UInt64 = 0
    public fileprivate(set) var occupancySamples: UInt64 = 0
    public fileprivate(set) var currentTargetFrames: UInt64 = 0
    public fileprivate(set) var targetAdjustments: UInt64 = 0
    public fileprivate(set) var targetIncreases: UInt64 = 0
    public fileprivate(set) var targetDecreases: UInt64 = 0
    public fileprivate(set) var underruns: UInt64 = 0
    public fileprivate(set) var overflowChunks: UInt64 = 0
    public fileprivate(set) var overflowFrames: UInt64 = 0
    public fileprivate(set) var arrivalIntervalSamples: UInt64 = 0
    public fileprivate(set) var totalArrivalIntervalNanoseconds: UInt64 = 0
    public fileprivate(set) var maximumArrivalIntervalNanoseconds: UInt64?
    public fileprivate(set) var arrivalJitterEstimateNanoseconds: UInt64 = 0

    fileprivate init(targetFrames: Int) {
        currentTargetFrames = UInt64(clamping: targetFrames)
    }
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
    /// Absent in older report files; populated by the Mac receiver in P6.
    public fileprivate(set) var playbackBuffer: RelayPlaybackMetrics?
    /// Optional for backward compatibility with earlier schema-v1 reports.
    /// Keys are RelayTimingStage raw values; timings never contain PCM samples.
    public fileprivate(set) var pipelineTimings: [String: RelayTimingSummary]?
    public fileprivate(set) var mediaEvents: [String: UInt64]?
    /// Last published stream only. Other counters accumulate for the entire connection.
    public fileprivate(set) var lastMediaStream: RelayMediaStreamReport?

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
    #if DEBUG
    private var stoppedRender: (id: UUID, trace: RelayPacketRender)?
    private var stoppedSessions: (id: UUID, history: RelayAudioSessionHistory)?
    #endif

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
        #if DEBUG
        stoppedRender = nil
        stoppedSessions = nil
        #endif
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

    /// Call only outside HAL/render callbacks: this collector takes a lock.
    public func recordTiming(_ stage: RelayTimingStage, nanoseconds: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        recordTimingLocked(stage, nanoseconds: nanoseconds)
    }

    /// One critical section per valid handoff, outside the render callback.
    /// Observation can run independently, so its duration is recorded separately.
    public func recordPlaybackHandoff(queueWait: UInt64, pcmWrite: UInt64, total: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        recordTimingLocked(.audioPlaybackQueueWait, nanoseconds: queueWait)
        recordTimingLocked(.audioPlaybackPCMWrite, nanoseconds: pcmWrite)
        recordTimingLocked(.audioPlaybackEnqueue, nanoseconds: total)
    }

    private func recordTimingLocked(_ stage: RelayTimingStage, nanoseconds: UInt64) {
        if counters.pipelineTimings == nil { counters.pipelineTimings = [:] }
        counters.pipelineTimings?[stage.rawValue, default: RelayTimingSummary()].record(nanoseconds: nanoseconds)
    }

    package func publishMediaStream(_ report: RelayMediaStreamReport) {
        lock.withLock {
            counters.lastMediaStream = report
            #if DEBUG
            if stoppedSessions?.id == report.streamID {
                counters.lastMediaStream?.audioSessions = stoppedSessions?.history
            }
            if stoppedRender?.id == report.streamID {
                counters.lastMediaStream?.packetRender = stoppedRender?.trace
            }
            #endif
        }
    }

    #if DEBUG
    public func recordStoppedSession(_ session: RelayAudioSessionHistory.Activation, streamID: UUID) {
        lock.withLock {
            if stoppedSessions?.id != streamID { stoppedSessions = (streamID, RelayAudioSessionHistory()) }
            stoppedSessions?.history.append(session)
            if counters.lastMediaStream?.streamID == streamID {
                counters.lastMediaStream?.audioSessions = stoppedSessions?.history
            }
        }
    }

    // Pausing retires a ring without retiring the negotiated stream. The
    // receiver and player can publish in either order during shutdown.
    public func recordStoppedRender(_ trace: RelayPacketRender, streamID: UUID) {
        lock.withLock {
            if stoppedRender?.id == streamID { stoppedRender?.trace.append(trace) }
            else { stoppedRender = (streamID, trace) }
            if counters.lastMediaStream?.streamID == streamID {
                counters.lastMediaStream?.packetRender = stoppedRender?.trace
            }
        }
    }
    #endif

    public func recordMediaEvent(_ event: RelayMediaEvent, count: UInt64 = 1) {
        lock.lock()
        defer { lock.unlock() }
        if counters.mediaEvents == nil { counters.mediaEvents = [:] }
        var value = counters.mediaEvents?[event.rawValue] ?? 0
        add(count, to: &value)
        counters.mediaEvents?[event.rawValue] = value
    }

    /// Counts application bytes delivered by Network.framework after decryption,
    /// including stream framing or media datagram headers, excluding TLS/DTLS/IP overhead.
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

    public func recordPlaybackBufferSample(
        occupancyFrames: Int,
        targetFrames: Int,
        arrivalJitterEstimateNanoseconds: UInt64
    ) {
        lock.lock()
        defer { lock.unlock() }

        let occupancy = byteCount(occupancyFrames)
        let target = byteCount(targetFrames)
        if counters.playbackBuffer == nil {
            counters.playbackBuffer = RelayPlaybackMetrics(targetFrames: targetFrames)
        }
        guard var playback = counters.playbackBuffer else { return }
        playback.currentOccupancyFrames = occupancy
        playback.minimumOccupancyFrames = min(
            playback.minimumOccupancyFrames ?? occupancy,
            occupancy
        )
        playback.maximumOccupancyFrames = max(
            playback.maximumOccupancyFrames ?? occupancy,
            occupancy
        )
        add(occupancy, to: &playback.totalOccupancyFrames)
        add(1, to: &playback.occupancySamples)
        playback.currentTargetFrames = target
        playback.arrivalJitterEstimateNanoseconds = arrivalJitterEstimateNanoseconds
        counters.playbackBuffer = playback
    }

    public func recordPlaybackBufferTargetAdjustment(
        previousTargetFrames: Int,
        newTargetFrames: Int
    ) {
        lock.lock()
        defer { lock.unlock() }

        if counters.playbackBuffer == nil {
            counters.playbackBuffer = RelayPlaybackMetrics(targetFrames: previousTargetFrames)
        }
        guard var playback = counters.playbackBuffer else { return }
        add(1, to: &playback.targetAdjustments)
        if newTargetFrames > previousTargetFrames {
            add(1, to: &playback.targetIncreases)
        } else if newTargetFrames < previousTargetFrames {
            add(1, to: &playback.targetDecreases)
        }
        playback.currentTargetFrames = byteCount(newTargetFrames)
        counters.playbackBuffer = playback
    }

    public func recordPlaybackUnderrun(count: UInt64 = 1) {
        lock.lock()
        defer { lock.unlock() }
        if counters.playbackBuffer == nil {
            counters.playbackBuffer = RelayPlaybackMetrics(targetFrames: 0)
        }
        guard var playback = counters.playbackBuffer else { return }
        add(count, to: &playback.underruns)
        counters.playbackBuffer = playback
    }

    public func recordPlaybackBufferOverflow(chunkCount: Int, frameCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        if counters.playbackBuffer == nil {
            counters.playbackBuffer = RelayPlaybackMetrics(targetFrames: 0)
        }
        guard var playback = counters.playbackBuffer else { return }
        add(byteCount(chunkCount), to: &playback.overflowChunks)
        add(byteCount(frameCount), to: &playback.overflowFrames)
        counters.playbackBuffer = playback
    }

    public func recordPlaybackArrivalInterval(
        nanoseconds: UInt64,
        jitterEstimateNanoseconds: UInt64
    ) {
        lock.lock()
        defer { lock.unlock() }
        if counters.playbackBuffer == nil {
            counters.playbackBuffer = RelayPlaybackMetrics(targetFrames: 0)
        }
        guard var playback = counters.playbackBuffer else { return }
        add(1, to: &playback.arrivalIntervalSamples)
        add(nanoseconds, to: &playback.totalArrivalIntervalNanoseconds)
        playback.maximumArrivalIntervalNanoseconds = max(
            playback.maximumArrivalIntervalNanoseconds ?? nanoseconds,
            nanoseconds
        )
        playback.arrivalJitterEstimateNanoseconds = jitterEstimateNanoseconds
        counters.playbackBuffer = playback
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
