import Foundation

public struct RelayPacket: Sendable {

    public enum PacketType: UInt8, Sendable {
        case control = 1
        case audio = 2
    }

    public let type: PacketType
    public let sequence: UInt32
    public let payload: Data

    public init(
        type: PacketType,
        sequence: UInt32,
        payload: Data
    ) {
        self.type = type
        self.sequence = sequence
        self.payload = payload
    }
}
