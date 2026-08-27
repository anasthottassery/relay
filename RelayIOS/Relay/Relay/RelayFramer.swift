import Foundation

struct RelayFramer {

    static func frame(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian

        var framed = Data(bytes: &length, count: 4)
        framed.append(data)

        return framed
    }
}
