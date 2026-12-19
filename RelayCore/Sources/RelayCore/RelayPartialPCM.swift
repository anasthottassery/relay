import Foundation

/// Only for an incomplete packet at its existing deadline. The receive worker
/// supplies authenticated, frame-aligned V1 fragments. Never wait for lookahead.
struct RelayPartialPCM {
    let payload: Data
    let retainedFrames: Int

    init?(format: RelayAudioFormat, fragments: [Int: Data], previous: Data?, next: Data?) {
        guard format.isValidForRelayV1, !fragments.isEmpty else { return nil }
        let size = format.maximumPayloadBytes
        let frameBytes = format.bytesPerFrame
        let stride = RelayMediaDatagram.fragmentBytes
        let count = (size + stride - 1) / stride
        guard stride.isMultiple(of: frameBytes), fragments.count < count else { return nil }

        var data = Data(count: size)
        var retained = 0
        for index in 0..<count {
            let start = index * stride
            let length = min(stride, size - start)
            if let bytes = fragments[index] {
                guard bytes.count == length else { return nil }
                data.replaceSubrange(start..<(start + length), with: bytes)
                retained += length / frameBytes
            } else {
                // Only the missing span is synthesized. Keep the two fades
                // disjoint even for a short final fragment at 44.1 kHz.
                let left = index > 0 ? fragments[index - 1] : previous
                let right = index + 1 < count ? fragments[index + 1] : next
                let frames = min(Int(format.sampleRateHz) / 2_000, length / frameBytes / 2)
                if frames > 0 {
                    Self.fade(from: left, into: &data, edge: start, frames: frames,
                              frameBytes: frameBytes, forward: true)
                    Self.fade(from: right, into: &data, edge: start + length, frames: frames,
                              frameBytes: frameBytes, forward: false)
                }
            }
        }
        guard retained > 0 else { return nil }
        payload = data
        retainedFrames = retained
    }

    /// Extend the adjoining sample toward zero for at most half a millisecond.
    /// All supported Relay hosts are little endian. Channels share the envelope.
    private static func fade(from source: Data?, into target: inout Data, edge: Int,
                             frames: Int, frameBytes: Int, forward: Bool) {
        guard let source, source.count >= frameBytes else { return }
        let sampleBytes = MemoryLayout<Float>.size
        let boundary = forward ? source.count - frameBytes : 0
        source.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            target.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                for channel in 0..<(frameBytes / sampleBytes) {
                    let offset = channel * sampleBytes
                    let sample = input.loadUnaligned(fromByteOffset: boundary + offset, as: Float.self)
                    guard sample.isFinite else { continue }
                    for i in 0..<frames {
                        let gain = Float(frames - i) / Float(frames + 1)
                        let position = forward ? edge + i * frameBytes : edge - (i + 1) * frameBytes
                        output.storeBytes(of: sample * gain, toByteOffset: position + offset, as: Float.self)
                    }
                }
            }
        }
    }
}
