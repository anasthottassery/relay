import Foundation

/// Converts the negotiated little-endian wire representation into planar Float32
/// channels for the platform audio graph. Rejects incomplete audio frames.
public enum RelayPCMDeinterleaver {
    public static func channels(from data: Data, channelCount: Int) -> [[Float]]? {
        guard channelCount == 1 || channelCount == 2,
              !data.isEmpty, data.count % (4 * channelCount) == 0 else { return nil }
        let frames = data.count / (4 * channelCount)
        var channels = Array(repeating: [Float](repeating: 0, count: frames), count: channelCount)
        data.withUnsafeBytes { raw in
            for frame in 0..<frames {
                for channel in 0..<channelCount {
                    let bits = raw.loadUnaligned(fromByteOffset: (frame * channelCount + channel) * 4,
                                                 as: UInt32.self)
                    channels[channel][frame] = Float(bitPattern: UInt32(littleEndian: bits))
                }
            }
        }
        return channels
    }
}
