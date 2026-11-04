import Foundation

public enum RelayPacketCodec {

    private static let version: UInt8 = 1
    private static let headerSize = 10

    public static func encode(_ packet: RelayPacket) -> Data {
        var data = Data()

        var version = Self.version
        var type = packet.type.rawValue
        var sequence = packet.sequence.bigEndian
        var length = UInt32(packet.payload.count).bigEndian

        data.append(&version, count: 1)
        data.append(&type, count: 1)

        data.append(contentsOf: withUnsafeBytes(of: &sequence) {
            Data($0)
        })

        data.append(contentsOf: withUnsafeBytes(of: &length) {
            Data($0)
        })

        data.append(packet.payload)

        return data
    }

    public static func decode(_ data: Data) -> RelayPacket? {
        guard data.count >= headerSize,
              data.count <= RelayFramer.maximumFrameSize else {
            return nil
        }

        let version = data[data.startIndex]

        guard version == Self.version else {
            return nil
        }

        let typeValue = data[data.startIndex + 1]

        guard let type = RelayPacket.PacketType(rawValue: typeValue) else {
            return nil
        }

        let sequenceStart = data.startIndex + 2

        let sequence = UInt32(data[sequenceStart])
            << 24
            | UInt32(data[sequenceStart + 1])
            << 16
            | UInt32(data[sequenceStart + 2])
            << 8
            | UInt32(data[sequenceStart + 3])

        let lengthStart = sequenceStart + 4

        let payloadLength = UInt32(data[lengthStart])
            << 24
            | UInt32(data[lengthStart + 1])
            << 16
            | UInt32(data[lengthStart + 2])
            << 8
            | UInt32(data[lengthStart + 3])

        let payloadStart = lengthStart + 4
        let payloadEnd = payloadStart + Int(payloadLength)

        guard data.count == payloadEnd else {
            return nil
        }

        let payload = Data(data[payloadStart..<payloadEnd])

        return RelayPacket(
            type: type,
            sequence: sequence,
            payload: payload
        )
    }
}
