import Foundation

/// Defaults for the first P6 playback-buffer experiments.
///
/// Packet counts are converted to audio frames by `RelayAdaptiveBufferController`;
/// limits therefore remain meaningful if a future Relay format changes packet size.
public struct RelayPlaybackBufferConfiguration: Equatable, Sendable {
    public let minimumTargetPackets: Int
    public let initialTargetPackets: Int
    public let maximumTargetPackets: Int
    public let stableIntervalsBeforeDecrease: Int
    public let adaptationEnabled: Bool

    public static let relayV1Default = RelayPlaybackBufferConfiguration(
        minimumTargetPackets: 2,
        initialTargetPackets: 4,
        maximumTargetPackets: 12,
        stableIntervalsBeforeDecrease: 200,
        adaptationEnabled: true
    )

    public init(
        minimumTargetPackets: Int,
        initialTargetPackets: Int,
        maximumTargetPackets: Int,
        stableIntervalsBeforeDecrease: Int,
        adaptationEnabled: Bool = true
    ) {
        self.minimumTargetPackets = minimumTargetPackets
        self.initialTargetPackets = initialTargetPackets
        self.maximumTargetPackets = maximumTargetPackets
        self.stableIntervalsBeforeDecrease = stableIntervalsBeforeDecrease
        self.adaptationEnabled = adaptationEnabled
    }

    public var isValid: Bool {
        minimumTargetPackets > 0
            && minimumTargetPackets <= initialTargetPackets
            && initialTargetPackets <= maximumTargetPackets
            && maximumTargetPackets <= 64
            && stableIntervalsBeforeDecrease > 0
    }
}

public enum RelayPlaybackBufferAdjustmentReason: String, Codable, Equatable, Sendable {
    case underrun
    case sustainedArrivalDelay
    case sustainedStability
}

public struct RelayPlaybackBufferAdjustment: Equatable, Sendable {
    public let previousTargetFrames: Int
    public let newTargetFrames: Int
    public let reason: RelayPlaybackBufferAdjustmentReason
}

/// Deterministic adaptive target policy. It observes application-level packet arrival
/// intervals and explicit playback starvation events; it does not infer TCP packet loss.
public struct RelayAdaptiveBufferController: Sendable {
    public let framesPerPacket: Int
    public let sampleRateHz: Int
    public let configuration: RelayPlaybackBufferConfiguration

    public private(set) var targetFrames: Int
    public private(set) var arrivalJitterEstimateNanoseconds: UInt64 = 0

    private var lateIntervalStreak = 0
    private var stableIntervalStreak = 0

    public init(
        format: RelayAudioFormat,
        configuration: RelayPlaybackBufferConfiguration = .relayV1Default
    ) {
        precondition(format.isValidForRelayV1)
        precondition(configuration.isValid)
        framesPerPacket = Int(format.framesPerPacket)
        sampleRateHz = Int(format.sampleRateHz)
        self.configuration = configuration
        targetFrames = Int(format.framesPerPacket) * configuration.initialTargetPackets
    }

    public var minimumTargetFrames: Int {
        framesPerPacket * configuration.minimumTargetPackets
    }

    public var maximumTargetFrames: Int {
        framesPerPacket * configuration.maximumTargetPackets
    }

    /// Records time between complete Relay audio packets at the receive callback.
    /// A single late interval cannot change the target. Three consecutive late
    /// intervals increase it by one packet; sustained stable delivery can lower it
    /// by one packet after the configured interval count.
    public mutating func observeArrival(
        intervalNanoseconds: UInt64,
        currentOccupancyFrames: Int
    ) -> RelayPlaybackBufferAdjustment? {
        let expected = expectedPacketIntervalNanoseconds
        let deviation = intervalNanoseconds >= expected
            ? intervalNanoseconds - expected
            : expected - intervalNanoseconds
        if arrivalJitterEstimateNanoseconds == 0 {
            arrivalJitterEstimateNanoseconds = deviation
        } else {
            arrivalJitterEstimateNanoseconds =
                arrivalJitterEstimateNanoseconds
                    - arrivalJitterEstimateNanoseconds / 8
                    + deviation / 8
        }

        guard configuration.adaptationEnabled else { return nil }

        if intervalNanoseconds >= expected + expected / 2 {
            lateIntervalStreak += 1
            stableIntervalStreak = 0
            guard lateIntervalStreak >= 3 else { return nil }
            lateIntervalStreak = 0
            return increaseTarget(byPackets: 1, reason: .sustainedArrivalDelay)
        }

        lateIntervalStreak = 0
        if deviation <= expected / 5,
           currentOccupancyFrames >= targetFrames - framesPerPacket {
            stableIntervalStreak += 1
            guard stableIntervalStreak >= configuration.stableIntervalsBeforeDecrease else {
                return nil
            }
            stableIntervalStreak = 0
            return decreaseTarget(byPackets: 1, reason: .sustainedStability)
        }

        stableIntervalStreak = 0
        return nil
    }

    public mutating func observeUnderrun() -> RelayPlaybackBufferAdjustment? {
        lateIntervalStreak = 0
        stableIntervalStreak = 0
        guard configuration.adaptationEnabled else { return nil }
        return increaseTarget(byPackets: 2, reason: .underrun)
    }

    private var expectedPacketIntervalNanoseconds: UInt64 {
        UInt64(framesPerPacket) * 1_000_000_000 / UInt64(sampleRateHz)
    }

    private mutating func increaseTarget(
        byPackets packets: Int,
        reason: RelayPlaybackBufferAdjustmentReason
    ) -> RelayPlaybackBufferAdjustment? {
        let next = min(maximumTargetFrames, targetFrames + framesPerPacket * packets)
        guard next != targetFrames else { return nil }
        let adjustment = RelayPlaybackBufferAdjustment(
            previousTargetFrames: targetFrames,
            newTargetFrames: next,
            reason: reason
        )
        targetFrames = next
        return adjustment
    }

    private mutating func decreaseTarget(
        byPackets packets: Int,
        reason: RelayPlaybackBufferAdjustmentReason
    ) -> RelayPlaybackBufferAdjustment? {
        let next = max(minimumTargetFrames, targetFrames - framesPerPacket * packets)
        guard next != targetFrames else { return nil }
        let adjustment = RelayPlaybackBufferAdjustment(
            previousTargetFrames: targetFrames,
            newTargetFrames: next,
            reason: reason
        )
        targetFrames = next
        return adjustment
    }
}

public struct RelayPlaybackChunk: Equatable, Sendable {
    public let data: Data
    public let frameCount: Int

    public init(data: Data, frameCount: Int) {
        self.data = data
        self.frameCount = frameCount
    }
}

public struct RelayPlaybackQueueEnqueueResult: Equatable, Sendable {
    public let accepted: Bool
    public let droppedChunkCount: Int
    public let droppedFrameCount: Int
}

/// A small FIFO bounded by audio frames, independent of the network packet size.
/// The owner supplies the number of frames already scheduled in AVAudioPlayerNode
/// so pending plus scheduled audio cannot exceed the same bound.
public struct RelayBoundedPlaybackQueue: Sendable {
    public let maximumFrames: Int
    public private(set) var queuedFrames = 0
    private var chunks: [RelayPlaybackChunk] = []

    public init(maximumFrames: Int) {
        precondition(maximumFrames > 0)
        self.maximumFrames = maximumFrames
    }

    public var isEmpty: Bool { chunks.isEmpty }

    public mutating func enqueue(
        _ chunk: RelayPlaybackChunk,
        scheduledFrames: Int
    ) -> RelayPlaybackQueueEnqueueResult {
        guard chunk.frameCount > 0,
              !chunk.data.isEmpty,
              chunk.frameCount <= maximumFrames else {
            return RelayPlaybackQueueEnqueueResult(
                accepted: false,
                droppedChunkCount: 1,
                droppedFrameCount: max(0, chunk.frameCount)
            )
        }

        let scheduled = max(0, scheduledFrames)
        var droppedChunks = 0
        var droppedFrames = 0
        while exceedsCapacity(
            scheduledFrames: scheduled,
            queuedFrames: queuedFrames,
            incomingFrames: chunk.frameCount
        ),
              !chunks.isEmpty {
            let removed = chunks.removeFirst()
            queuedFrames -= removed.frameCount
            droppedChunks += 1
            droppedFrames += removed.frameCount
        }

        guard !exceedsCapacity(
            scheduledFrames: scheduled,
            queuedFrames: queuedFrames,
            incomingFrames: chunk.frameCount
        ) else {
            return RelayPlaybackQueueEnqueueResult(
                accepted: false,
                droppedChunkCount: droppedChunks + 1,
                droppedFrameCount: droppedFrames + chunk.frameCount
            )
        }

        chunks.append(chunk)
        queuedFrames += chunk.frameCount
        return RelayPlaybackQueueEnqueueResult(
            accepted: true,
            droppedChunkCount: droppedChunks,
            droppedFrameCount: droppedFrames
        )
    }

    public mutating func dequeue() -> RelayPlaybackChunk? {
        guard !chunks.isEmpty else { return nil }
        let chunk = chunks.removeFirst()
        queuedFrames -= chunk.frameCount
        return chunk
    }

    private func exceedsCapacity(
        scheduledFrames: Int,
        queuedFrames: Int,
        incomingFrames: Int
    ) -> Bool {
        let (scheduledAndQueued, firstOverflow) = max(0, scheduledFrames)
            .addingReportingOverflow(queuedFrames)
        let (total, secondOverflow) = scheduledAndQueued
            .addingReportingOverflow(incomingFrames)
        return firstOverflow || secondOverflow || total > maximumFrames
    }
}
