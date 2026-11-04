import Foundation

/// Wire-level PCM description agreed by both peers before an audio stream starts.
public struct RelayAudioFormat: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public enum Encoding: String, Codable, Sendable {
        case linearPCM
    }

    public enum SampleRepresentation: String, Codable, Sendable {
        case float32
    }

    public enum ByteOrder: String, Codable, Sendable {
        case littleEndian
    }

    public enum ChannelLayout: String, Codable, Sendable {
        case mono
        case stereoLeftRight
    }

    public let sampleRateHz: UInt32
    public let channelCount: UInt16
    public let encoding: Encoding
    public let sampleRepresentation: SampleRepresentation
    public let byteOrder: ByteOrder
    public let channelLayout: ChannelLayout
    public let interleaved: Bool
    public let framesPerPacket: UInt16

    public init(
        sampleRateHz: UInt32,
        channelCount: UInt16,
        encoding: Encoding = .linearPCM,
        sampleRepresentation: SampleRepresentation = .float32,
        byteOrder: ByteOrder = .littleEndian,
        channelLayout: ChannelLayout,
        interleaved: Bool = true,
        framesPerPacket: UInt16
    ) {
        self.sampleRateHz = sampleRateHz
        self.channelCount = channelCount
        self.encoding = encoding
        self.sampleRepresentation = sampleRepresentation
        self.byteOrder = byteOrder
        self.channelLayout = channelLayout
        self.interleaved = interleaved
        self.framesPerPacket = framesPerPacket
    }

    public var isValidForRelayV1: Bool {
        let supportedSampleRate = sampleRateHz == 44_100 || sampleRateHz == 48_000
        let validLayout = (channelCount == 1 && channelLayout == .mono)
            || (channelCount == 2 && channelLayout == .stereoLeftRight)

        return supportedSampleRate
            && validLayout
            && encoding == .linearPCM
            && sampleRepresentation == .float32
            && byteOrder == .littleEndian
            && interleaved
            && UInt32(framesPerPacket) == sampleRateHz / 100
    }

    public var bytesPerFrame: Int {
        Int(channelCount) * MemoryLayout<Float>.size
    }

    public var maximumPayloadBytes: Int {
        Int(framesPerPacket) * bytesPerFrame
    }

    public var identifier: String {
        "pcm-f32le-interleaved-\(sampleRateHz)-\(channelLayout.rawValue)-\(framesPerPacket)f"
    }

    public var description: String {
        let kilohertz = Double(sampleRateHz) / 1_000
        let rate = kilohertz.rounded() == kilohertz
            ? "\(Int(kilohertz)) kHz"
            : "\(String(format: "%.1f", kilohertz)) kHz"
        let channels = channelLayout == .mono ? "mono" : "stereo L/R"
        return "\(rate) \(channels) Float32 LE interleaved, \(framesPerPacket) frames/packet"
    }

    /// Relay V1's initial receiver/transmitter capabilities, ordered by preferred rate.
    public static let standardCapabilities: [RelayAudioFormat] = [
        make(sampleRateHz: 48_000, channels: 1),
        make(sampleRateHz: 48_000, channels: 2),
        make(sampleRateHz: 44_100, channels: 1),
        make(sampleRateHz: 44_100, channels: 2),
    ]

    private static func make(sampleRateHz: UInt32, channels: UInt16) -> RelayAudioFormat {
        RelayAudioFormat(
            sampleRateHz: sampleRateHz,
            channelCount: channels,
            channelLayout: channels == 1 ? .mono : .stereoLeftRight,
            framesPerPacket: UInt16(sampleRateHz / 100)
        )
    }
}

/// Chooses the closest receiver-supported format while preserving source channel count.
public enum RelayAudioFormatNegotiator {
    public static func select(
        sourceSampleRateHz: Double,
        sourceChannelCount: UInt16,
        peerCapabilities: [RelayAudioFormat]
    ) -> RelayAudioFormat? {
        guard sourceSampleRateHz.isFinite,
              sourceSampleRateHz > 0,
              sourceChannelCount == 1 || sourceChannelCount == 2 else {
            return nil
        }

        let candidates = peerCapabilities.filter {
            $0.isValidForRelayV1 && $0.channelCount == sourceChannelCount
        }
        guard !candidates.isEmpty else { return nil }

        if let exact = candidates.first(where: {
            abs(Double($0.sampleRateHz) - sourceSampleRateHz) < 0.5
        }) {
            return exact
        }

        return candidates.min { left, right in
            let leftDistance = abs(Double(left.sampleRateHz) - sourceSampleRateHz)
            let rightDistance = abs(Double(right.sampleRateHz) - sourceSampleRateHz)
            if leftDistance == rightDistance {
                return left.sampleRateHz == 48_000
            }
            return leftDistance < rightDistance
        }
    }
}
