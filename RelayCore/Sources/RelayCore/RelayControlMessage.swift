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
        case listeningState
        case sourcePlaybackStatus
        case startSharing
        case sharingStartResult
        case ping
        case pong
    }

    /// Version of the control-message protocol, independent of the packet envelope version.
    public static let currentProtocolVersion: UInt16 = 7

    public let kind: Kind
    public let protocolVersion: UInt16
    public let requestID: UUID
    public let deviceName: String?
    public let deviceID: UUID?
    public let supportedAudioFormats: [RelayAudioFormat]?
    public let audioFormat: RelayAudioFormat?
    public let rejectionReason: String?
    /// Only transmitted inside the paired TLS control stream. Never log this key.
    public let mediaOffer: RelayMediaOffer?
    public let playbackPaused: Bool?
    public let playbackStatus: String?
    /// Binds an explicit remote sharing request to its authenticated connection.
    public let sessionID: UUID?
    public let supportsMediaGrants: Bool?
    public let supportsCompactPCM: Bool?
    public let supportsChannelCopy: Bool?

    public init(
        kind: Kind,
        protocolVersion: UInt16 = RelayControlMessage.currentProtocolVersion,
        requestID: UUID = UUID(),
        deviceName: String? = nil,
        deviceID: UUID? = nil,
        supportedAudioFormats: [RelayAudioFormat]? = nil,
        audioFormat: RelayAudioFormat? = nil,
        rejectionReason: String? = nil,
        mediaOffer: RelayMediaOffer? = nil,
        playbackPaused: Bool? = nil,
        playbackStatus: String? = nil,
        sessionID: UUID? = nil,
        supportsMediaGrants: Bool? = nil,
        supportsCompactPCM: Bool? = nil,
        supportsChannelCopy: Bool? = nil
    ) {
        self.kind = kind
        self.protocolVersion = protocolVersion
        self.requestID = requestID
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.supportedAudioFormats = supportedAudioFormats
        self.audioFormat = audioFormat
        self.rejectionReason = rejectionReason
        self.mediaOffer = mediaOffer
        self.playbackPaused = playbackPaused
        self.playbackStatus = playbackStatus
        self.sessionID = sessionID
        self.supportsMediaGrants = supportsMediaGrants
        self.supportsCompactPCM = supportsCompactPCM
        self.supportsChannelCopy = supportsChannelCopy
    }
}

public struct RelayMediaOffer: Codable, Equatable, Sendable {
    public let port: UInt16
    public let key: Data
    public let usesMediaGrants: Bool?
    public let usesCompactPCM: Bool?
    public let usesChannelCopy: Bool?
    public init(port: UInt16, key: Data, usesMediaGrants: Bool? = nil, usesCompactPCM: Bool? = nil,
                usesChannelCopy: Bool? = nil) {
        self.port = port
        self.key = key
        self.usesMediaGrants = usesMediaGrants
        self.usesCompactPCM = usesCompactPCM
        self.usesChannelCopy = usesChannelCopy
    }
    public var isValid: Bool {
        port > 0 && key.count == 32 && (usesCompactPCM != true || usesMediaGrants == true)
            && (usesChannelCopy != true || usesCompactPCM == true)
    }
    public func isCompatible(with format: RelayAudioFormat, advertisedCompactPCM: Bool,
                             advertisedChannelCopy: Bool = false) -> Bool {
        isValid && format.isValidForRelayV1
            && (usesChannelCopy != true || advertisedChannelCopy)
            && (usesCompactPCM != true || (advertisedCompactPCM && RelayCompactPCM.supports(format)))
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
