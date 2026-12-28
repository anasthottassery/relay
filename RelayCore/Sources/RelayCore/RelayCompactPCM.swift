import Foundation

/// Stateless wire conversion for one 10 ms, 48 kHz stereo packet. The
/// capture, assembly, partial repair and render interfaces stay Float32.
public enum RelayCompactPCM {
    public static func supports(_ format: RelayAudioFormat) -> Bool {
        format.isValidForRelayV1 && format.sampleRateHz == 48_000 && format.channelCount == 2
    }

    static func pack(_ input: Data) -> Data {
        var output = Data(count: input.count / 2)
        input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for i in 0..<(src.count / 4) {
                    let sample = src.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    let limited = sample.isFinite ? max(-1, min(1, sample)) : 0
                    let value = Int16(clamping: Int((limited * 32768).rounded()))
                    dst.storeBytes(of: value.littleEndian, toByteOffset: i * 2, as: Int16.self)
                }
            }
        }
        return output
    }

    static func expand(_ input: Data) -> Data {
        var output = Data(count: input.count * 2)
        input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for i in 0..<(src.count / 2) {
                    let word = src.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                    let sample = Float(Int16(littleEndian: word)) / 32768
                    dst.storeBytes(of: sample, toByteOffset: i * 4, as: Float.self)
                }
            }
        }
        return output
    }
}
