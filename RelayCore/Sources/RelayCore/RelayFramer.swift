import Foundation

public enum RelayFramer {

    public static let maximumFrameSize = 1_048_576

    public static func frame(_ data: Data) -> Data {
        precondition(
            data.count <= maximumFrameSize,
            "Frame exceeds maximum size"
        )

        var length = UInt32(data.count).bigEndian

        var framed = Data(
            bytes: &length,
            count: MemoryLayout<UInt32>.size
        )

        framed.append(data)

        return framed
    }
}
