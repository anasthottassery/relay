import Foundation

/// A player must schedule more than one hardware render quantum ahead. Otherwise
/// its async render completions arrive too late to fill the remainder of that quantum.
public enum RelayPlaybackSchedulingBudget {
    public static func targetFrames(ioBufferDuration: Double, wireSampleRate: Double,
                                    framesPerPacket: Int, baseTargetFrames: Int,
                                    maximumFrames: Int) -> Int {
        precondition(framesPerPacket > 0 && baseTargetFrames > 0 && maximumFrames >= baseTargetFrames)
        guard ioBufferDuration.isFinite, ioBufferDuration > 0,
              wireSampleRate.isFinite, wireSampleRate > 0 else { return baseTargetFrames }
        // Express the hardware duration in wire-format frames, even when the
        // engine resamples to a different hardware sample rate. Two packets leave
        // a bounded refill margin for asynchronous completion handling.
        let packets = ceil(ioBufferDuration * wireSampleRate / Double(framesPerPacket)) + 2
        guard packets < Double(maximumFrames / framesPerPacket) else { return maximumFrames }
        return max(baseTargetFrames, Int(packets) * framesPerPacket)
    }
}
