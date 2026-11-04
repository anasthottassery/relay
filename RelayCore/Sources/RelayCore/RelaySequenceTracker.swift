import Foundation

public struct RelaySequenceDiscontinuity: Equatable, Sendable {
    /// Forward sequence numbers inferred to be absent. Zero means duplicate,
    /// stale, or otherwise non-forward input; it is still a discontinuity.
    public let missingCount: UInt32
}

/// Tracks application sequence continuity without equating it to TCP packet loss.
public struct RelaySequenceTracker: Sendable {
    private var expectedSequence: UInt32?

    public init() {}

    /// Returns nil for the first observed packet and for contiguous packets.
    /// Sequence arithmetic wraps at UInt32.max. A backward/duplicate value is
    /// reported as a discontinuity with no inferred forward gap.
    public mutating func observe(_ sequence: UInt32) -> RelaySequenceDiscontinuity? {
        let previousExpectedSequence = expectedSequence
        defer { self.expectedSequence = sequence &+ 1 }

        guard let previousExpectedSequence,
              sequence != previousExpectedSequence else {
            return nil
        }

        let forwardDistance = sequence &- previousExpectedSequence
        let missingCount = forwardDistance < 0x8000_0000
            ? forwardDistance
            : 0
        return RelaySequenceDiscontinuity(missingCount: missingCount)
    }
}
