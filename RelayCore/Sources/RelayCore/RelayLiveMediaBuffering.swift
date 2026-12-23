import Foundation

/// Receiver-only live-media policy. No format or wire-protocol change.
/// Targets are local buffering allowances, not measured end-to-end latency.
public enum RelayLiveMediaBuffering {
    public static let initialPackets = 8
    public static let maximumPackets = 30
    public static let capacity = 64
    // Reclaim one 10 ms interval over 200 consecutive well-supplied outputs.
    static let catchUpPackets = 200
    static let catchUpStep = 1.0 / Double(catchUpPackets)
    // Retain split fragments through the maximum jitter allowance plus 40 ms.
    public static let reassemblyLifetimeNanoseconds: UInt64 = 340_000_000

    public static func makePlayout(payloadBytes: Int, reclaimDelay: Bool = false) -> RelayDeadlinePlayout {
        RelayDeadlinePlayout(payloadBytes: payloadBytes, targetPackets: initialPackets,
            capacity: capacity, correctClockDrift: true, maximumTargetPackets: maximumPackets,
            reclaimDelay: reclaimDelay)
    }

    public static func makeReassembler(streamID: UUID, payloadBytes: Int) -> RelayMediaReassembler {
        RelayMediaReassembler(streamID: streamID, payloadBytes: payloadBytes,
            capacity: capacity, lifetimeNanoseconds: reassemblyLifetimeNanoseconds)
    }
}
