import Foundation

/// Stateless wire conversion for one 10 ms, 48 kHz stereo packet. The
/// capture, assembly, partial repair and render interfaces stay Float32.
public enum RelayCompactPCM {
    public static func supports(_ format: RelayAudioFormat) -> Bool {
        format.isValidForRelayV1 && format.sampleRateHz == 48_000 && format.channelCount == 2
    }

    /// Input is the already negotiated S16LE packet. Only collapse channels
    /// when every pair matches. A single differing bit retains ordinary V3.
    static func identicalChannel(_ stereo: Data) -> Data? {
        guard stereo.count == 1920 else { return nil }
        return stereo.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Data? in
            var silent = true
            for offset in stride(from: 0, to: 1920, by: 4) {
                let left = src.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                guard left == src.loadUnaligned(fromByteOffset: offset + 2, as: UInt16.self) else { return nil }
                if left != 0 { silent = false }
            }
            if silent { return Data([0, 0]) }
            var channel = Data(count: 960)
            channel.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for i in 0..<480 {
                    let word = src.loadUnaligned(fromByteOffset: i * 4, as: UInt16.self)
                    dst.storeBytes(of: word, toByteOffset: i * 2, as: UInt16.self)
                }
            }
            return channel
        }
    }

    static func restoreIdenticalChannel(_ channel: Data) -> Data? {
        if channel.count == 2 { return channel == Data([0, 0]) ? Data(count: 3840) : nil }
        guard channel.count == 960 else { return nil }
        var output = Data(count: 3840)
        channel.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for i in 0..<480 {
                    let word = src.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                    let sample = Float(Int16(littleEndian: word)) / 32768
                    dst.storeBytes(of: sample, toByteOffset: i * 8, as: Float.self)
                    dst.storeBytes(of: sample, toByteOffset: i * 8 + 4, as: Float.self)
                }
            }
        }
        return output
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
