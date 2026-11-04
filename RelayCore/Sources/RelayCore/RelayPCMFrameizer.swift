import Foundation

/// Accumulates mono Float32 samples and emits fixed-size PCM payloads.
/// Platform adapters are responsible for validating that their input is mono Float32.
public final class RelayPCMFrameizer {
    public let frameSize: Int
    private var pendingSamples: [Float] = []

    public init(frameSize: Int) {
        precondition(frameSize > 0, "Frame size must be positive")
        self.frameSize = frameSize
    }

    public func process(samples: UnsafeBufferPointer<Float>) -> [Data] {
        pendingSamples.append(contentsOf: samples)

        var frames: [Data] = []
        var consumedSamples = 0
        while pendingSamples.count - consumedSamples >= frameSize {
            let start = pendingSamples.index(pendingSamples.startIndex, offsetBy: consumedSamples)
            let end = pendingSamples.index(start, offsetBy: frameSize)
            let frameSamples = Array(pendingSamples[start..<end])
            let frameData = frameSamples.withUnsafeBytes { Data($0) }
            frames.append(frameData)
            consumedSamples += frameSize
        }

        if consumedSamples > 0 {
            pendingSamples.removeFirst(consumedSamples)
        }
        return frames
    }

    public func reset() {
        pendingSamples.removeAll(keepingCapacity: true)
    }

    /// Emits the remaining samples as a short final frame when a source ends.
    public func flush() -> Data? {
        guard !pendingSamples.isEmpty else { return nil }
        let finalFrame = pendingSamples.withUnsafeBytes { Data($0) }
        pendingSamples.removeAll(keepingCapacity: true)
        return finalFrame
    }
}
