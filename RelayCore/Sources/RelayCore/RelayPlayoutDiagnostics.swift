/// One summary per live receiver. The media queue owns this value.
/// Wall time comes from the receiver's monotonic clock. A pause ends the
/// interval, but keeps the counters and maxima for the final stream report.
package struct RelayPlayoutDiagnostics: Sendable {
    private let maximumTarget: Int
    package init(priority: RelayPlaybackPriority = .continuity) {
        peakTarget = priority.initialPackets
        maximumTarget = priority.maximumPackets
    }

    private var firstArrival: UInt64?
    private var lastArrival: UInt64?
    private var intervals = 0
    private var peakTarget: Int
    private var maximumGap: UInt64 = 0
    private var outputs: UInt64 = 0
    private var missing: UInt64 = 0
    private var steadyOutputs: UInt64 = 0
    private var steadyMissing: UInt64 = 0
    private var steadyMissingAtCap: UInt64 = 0
    private var partialPackets: UInt64 = 0
    private var retainedFrames: UInt64 = 0
    private var steadyPartialPackets: UInt64 = 0

    package mutating func endInterval() {
        firstArrival = nil
        lastArrival = nil
    }

    /// Call only for fully assembled packets while playback is enabled.
    package mutating func arrival(now: UInt64, targetPackets: Int) {
        if firstArrival == nil {
            firstArrival = now
            intervals += 1
        }
        if let lastArrival, now >= lastArrival {
            maximumGap = max(maximumGap, now - lastArrival)
        }
        lastArrival = now
        peakTarget = max(peakTarget, targetPackets)
    }

    package mutating func output(now: UInt64, concealed: Bool, targetPackets: Int,
                                 retainedPartialFrames: Int = 0) {
        guard let firstArrival, now >= firstArrival else { return }
        outputs += 1
        if concealed { missing += 1 }
        if retainedPartialFrames > 0 {
            partialPackets += 1
            retainedFrames += UInt64(retainedPartialFrames)
        }
        guard now - firstArrival >= 1_000_000_000 else { return }
        steadyOutputs += 1
        if retainedPartialFrames > 0 { steadyPartialPackets += 1 }
        if concealed {
            steadyMissing += 1
            if targetPackets == maximumTarget { steadyMissingAtCap += 1 }
        }
    }

    package var context: [String: String] {
        [
            "activePlayoutIntervals": String(intervals),
            "activeMaxCompletePacketGapNanoseconds": String(maximumGap),
            "deadlinePeakTargetMilliseconds": String(peakTarget * 10),
            "partialPlayoutPackets": String(partialPackets),
            "partialPlayoutRetainedFrames": String(retainedFrames),
            "postWarmupPartialPlayoutPackets": String(steadyPartialPackets),
            "streamPlayoutPackets": String(outputs),
            "streamConcealedPackets": String(missing),
            "postWarmupPlayoutPackets": String(steadyOutputs),
            "postWarmupConcealedPackets": String(steadyMissing),
            "postWarmupConcealedAtMaxTarget": String(steadyMissingAtCap)
        ]
    }
}
