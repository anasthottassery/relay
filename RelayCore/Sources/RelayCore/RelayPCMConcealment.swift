import Foundation

/// Producer-side, causal concealment for whole missed 10 ms deadlines.
/// Retain two contiguous real packets. Never learn from replacement audio.
/// One instance per active Video sync writer, never used on the render thread.
public struct RelayPCMConcealment {
    public enum Kind: Sendable { case original, continuation, fade, empty }
    private let frames: Int
    private let channels: Int
    private var previous: Data?
    private var latest: Data?
    private var sequence: UInt32?
    private var missing = 0
    private var period = 0
    private var history: [Float]

    public init(format: RelayAudioFormat) {
        precondition(format.isValidForRelayV1)
        frames = Int(format.framesPerPacket)
        channels = Int(format.channelCount)
        history = Array(repeating: 0, count: 2 * frames * channels)
    }

    public mutating func reset() {
        latest = nil
        previous = nil
        sequence = nil
        missing = 0
        period = 0
    }

    public mutating func process(_ output: RelayDeadlinePlayout.Output) -> (RelayDeadlinePlayout.Output, Kind) {
        let packet = output.packet
        guard packet.type == .audio, packet.payload.count == frames * channels * 4 else {
            reset()
            return (output, .empty)
        }
        if let sequence, packet.sequence != sequence &+ 1 { reset() }
        sequence = packet.sequence
        guard output.concealed else {
            previous = missing == 0 ? latest : nil
            latest = packet.payload
            missing = 0
            return (output, .original)
        }
        guard output.retainedPartialFrames == 0 else {
            reset()
            return (output, .original)
        }
        guard let latest, missing < 3 else { return (output, .empty) }
        if missing == 0 {
            let bytes = latest.count
            history.withUnsafeMutableBytes { buffer in
                if let previous { previous.copyBytes(to: buffer, count: bytes) }
                latest.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buffer[bytes...]))
            }
            period = previous == nil ? 0 : matchingPeriod()
        } else if period == 0 {
            return (output, .empty)
        }

        let offset = missing * frames
        missing += 1
        let fade = frames / 10
        let end = 2 * frames
        if period == 0 {
            // Without a reliable match, only smooth the cut to silence.
            let last = history.suffix(channels)
            guard last.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
                  last.contains(where: { $0 != 0 }) else { return (output, .empty) }
        }
        var data = Data(count: packet.payload.count)
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in 0..<(period == 0 ? fade : frames) {
                let t = offset + i
                let index = period == 0 ? end - 1 : end - period + t % period
                // Sustain for 10 ms, then taper to zero over 20 ms. Blend
                // from the last real frame to avoid a step at a weak match.
                let gain = period == 0 ? Float(fade - 1 - i) / Float(fade)
                    : min(1, Float(3 * frames - 1 - t) / Float(2 * frames))
                let blend = min(1, Float(t + 1) / Float(fade))
                for ch in 0..<channels {
                    let a = history[(end - 1) * channels + ch]
                    let b = history[index * channels + ch]
                    let value = (a * (1 - blend) + b * blend) * gain
                    bytes.storeBytes(of: value, toByteOffset: (i * channels + ch) * 4, as: Float.self)
                }
            }
        }
        let replacement = RelayPacket(type: .audio, sequence: packet.sequence, payload: data)
        // Retain the hole. Authenticated audio always gets a chance to replace it.
        return (.init(packet: replacement, concealed: true, retainedPartialFrames: 0),
                period == 0 ? .fade : .continuation)
    }

    /// Compare the last 5 ms against lags of 2.5–15 ms. One common lag
    /// preserves the relationship between channels. Coarse search is bounded
    /// to about 150 candidates. Validate the best neighborhood at full rate.
    private func matchingPeriod() -> Int {
        guard history.allSatisfy({ $0.isFinite && abs($0) <= 1 }) else { return 0 }
        let end = frames * 2
        let start = end - frames / 2
        let minimum = frames / 4
        func mismatch(_ lag: Int, step: Int) -> Float {
            var energy: Float = 0, error: Float = 0
            var i = start
            while i < end {
                for ch in 0..<channels {
                    let a = history[i * channels + ch]
                    let b = history[(i - lag) * channels + ch]
                    error += (a - b) * (a - b)
                    energy += a * a + b * b
                }
                i += step
            }
            return energy > 0.00001 ? error / energy : 1
        }
        var best: Float = 1
        var lag = minimum
        for i in stride(from: minimum, through: start, by: 4) {
            let score = mismatch(i, step: 6)
            if score < best { best = score; lag = i }
        }
        let coarse = lag
        best = 1
        for i in max(minimum, coarse - 3)...min(start, coarse + 3) {
            let score = mismatch(i, step: 1)
            if score < best { best = score; lag = i }
        }
        return best <= 0.15 ? lag : 0
    }
}
