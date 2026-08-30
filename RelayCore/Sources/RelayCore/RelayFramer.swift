
import Foundation

public enum RelayFramer {

    public static func frame(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian

        var framed = Data(
            bytes: &length,
            count: MemoryLayout<UInt32>.size
        )

        framed.append(data)

        return framed
    }
}
