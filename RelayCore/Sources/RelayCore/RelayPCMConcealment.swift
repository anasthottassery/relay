import Foundation
import RelayDSP

/// Producer-side, causal concealment for whole missed 10 ms deadlines.
/// Retain two contiguous real packets. Never learn from replacement audio.
/// One instance per active Video sync writer, never used on the render thread.
public struct RelayPCMConcealment {
    public enum Kind: Sendable { case original, continuation, fade, empty }
    private let frames: Int
    private let channels: Int
    private var previous: Data?
    private var latest: Data?
    private var sequence: UInt32?
    private var missing = 0
    private var period = 0
    private var history: [Float]

    public init(format: RelayAudioFormat) {
        precondition(format.isValidForRelayV1)
        frames = Int(format.framesPerPacket)
        channels = Int(format.channelCount)
        history = Array(repeating: 0, count: 2 * frames * channels)
    }

    public mutating func reset() {
        latest = nil
        previous = nil
        sequence = nil
        missing = 0
        period = 0
    }

    public mutating func process(_ output: RelayDeadlinePlayout.Output) -> (RelayDeadlinePlayout.Output, Kind) {
        let packet = output.packet
        guard packet.type == .audio, packet.payload.count == frames * channels * 4 else {
            reset()
            return (output, .empty)
        }
        if let sequence, packet.sequence != sequence &+ 1 { reset() }
        sequence = packet.sequence
        guard output.concealed else {
            previous = missing == 0 ? latest : nil
            latest = packet.payload
            missing = 0
            return (output, .original)
        }
        guard output.retainedPartialFrames == 0 else {
            reset()
            return (output, .original)
        }
        guard let latest, missing < 3 else { return (output, .empty) }
        if missing == 0 {
            let bytes = latest.count
            history.withUnsafeMutableBytes { buffer in
                if let previous { previous.copyBytes(to: buffer, count: bytes) }
                latest.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buffer[bytes...]))
            }
            period = previous == nil ? 0 : -1
        } else if period <= 0 {
            return (output, .empty)
        }

        // One bounded native call per replacement, outside the render thread.
        var data = Data(count: packet.payload.count)
        let lag = history.withUnsafeBufferPointer { input in
            data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                RelayDSPFillGap(input.baseAddress, input.count, Int32(frames), Int32(channels),
                                Int32(missing), Int32(period), bytes.baseAddress, bytes.count)
            }
        }
        missing += 1
        period = Int(lag)
        guard lag >= 0 else { return (output, .empty) }
        let replacement = RelayPacket(type: .audio, sequence: packet.sequence, payload: data)
        // Retain the hole. Authenticated audio always gets a chance to replace it.
        return (.init(packet: replacement, concealed: true, retainedPartialFrames: 0),
                period == 0 ? .fade : .continuation)
    }
}
