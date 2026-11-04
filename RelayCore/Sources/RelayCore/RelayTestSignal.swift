import Foundation

/// Deterministic PCM fixtures used by repeatable audio tests.
public enum RelayTestSignal {
    public static func monoSine(
        frequencyHz: Double,
        sampleRate: Double = 48_000,
        startingSample: UInt64 = 0,
        frameCount: Int,
        amplitude: Float = 0.25
    ) -> [Float] {
        precondition(frequencyHz > 0 && sampleRate > 0)
        precondition(frameCount >= 0)

        return (0..<frameCount).map { offset in
            let sampleIndex = startingSample + UInt64(offset)
            let phase = 2 * Double.pi * frequencyHz * Double(sampleIndex) / sampleRate
            return amplitude * Float(sin(phase))
        }
    }

    /// Returns separate left/right channels with distinct tones for channel-order checks.
    public static func stereoSine(
        leftFrequencyHz: Double = 440,
        rightFrequencyHz: Double = 880,
        sampleRate: Double = 48_000,
        startingSample: UInt64 = 0,
        frameCount: Int,
        amplitude: Float = 0.25
    ) -> (left: [Float], right: [Float]) {
        (
            left: monoSine(
                frequencyHz: leftFrequencyHz,
                sampleRate: sampleRate,
                startingSample: startingSample,
                frameCount: frameCount,
                amplitude: amplitude
            ),
            right: monoSine(
                frequencyHz: rightFrequencyHz,
                sampleRate: sampleRate,
                startingSample: startingSample,
                frameCount: frameCount,
                amplitude: amplitude
            )
        )
    }
}
