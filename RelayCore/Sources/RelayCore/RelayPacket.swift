import Foundation

public struct RelayPacket: Sendable {

    public enum PacketType: UInt8, Sendable {
        case control = 1
        case audio = 2
    }

    public let type: PacketType
    public let sequence: UInt32
    public let payload: Data
    /// Sender-local uptime. Never serialized or compared to a peer clock.
    public let capturedAt: UInt64?
    /// Receiver-owned identifier, carried only by negotiated DTLS media.
    package var mediaGrantID: UInt64?
    /// Local uptime at complete reassembly. Never transmitted to the sender.
    package var assembledAt: UInt64?
    /// Local playout instruction only. Never encoded into a packet or datagram.
    public internal(set) var isCatchingUp = false

    public init(
        type: PacketType,
        sequence: UInt32,
        payload: Data,
        capturedAt: UInt64? = nil
    ) {
        self.type = type
        self.sequence = sequence
        self.payload = payload
        self.capturedAt = capturedAt
    }
}
