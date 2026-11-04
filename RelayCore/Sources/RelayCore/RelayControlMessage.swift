import Foundation

/// Control-plane messages exchanged between Relay peers.
/// Audio payloads remain in `RelayPacket` packets of type `.audio`.
public struct RelayControlMessage: Codable, Equatable, Sendable {

    public enum Kind: String, Codable, Sendable {
        case hello
        case helloAck
        case audioFormatOffer
        case audioFormatAccepted
        case audioFormatRejected
        case audioStreamEnded
        case ping
        case pong
    }

    /// Version of the control-message protocol, independent of the packet envelope version.
    public static let currentProtocolVersion: UInt16 = 4

    public let kind: Kind
    public let protocolVersion: UInt16
    public let requestID: UUID
    public let deviceName: String?
    public let supportedAudioFormats: [RelayAudioFormat]?
    public let audioFormat: RelayAudioFormat?
    public let rejectionReason: String?

    public init(
        kind: Kind,
        protocolVersion: UInt16 = RelayControlMessage.currentProtocolVersion,
        requestID: UUID = UUID(),
        deviceName: String? = nil,
        supportedAudioFormats: [RelayAudioFormat]? = nil,
        audioFormat: RelayAudioFormat? = nil,
        rejectionReason: String? = nil
    ) {
        self.kind = kind
        self.protocolVersion = protocolVersion
        self.requestID = requestID
        self.deviceName = deviceName
        self.supportedAudioFormats = supportedAudioFormats
        self.audioFormat = audioFormat
        self.rejectionReason = rejectionReason
    }
}

/// JSON encoding for the initial Relay control-message payload format.
/// Creating an encoder/decoder per call avoids sharing mutable codec instances across queues.
public enum RelayControlCodec {

    public static let maximumMessageBytes = 16 * 1024

    public static func encode(_ message: RelayControlMessage) throws -> Data {
        let data = try JSONEncoder().encode(message)
        guard data.count <= maximumMessageBytes else {
            throw RelayControlCodecError.messageTooLarge
        }
        return data
    }

    public static func decode(_ data: Data) throws -> RelayControlMessage {
        guard data.count <= maximumMessageBytes else {
            throw RelayControlCodecError.messageTooLarge
        }
        return try JSONDecoder().decode(RelayControlMessage.self, from: data)
    }
}

public enum RelayControlCodecError: Error, Equatable {
    case messageTooLarge
}
