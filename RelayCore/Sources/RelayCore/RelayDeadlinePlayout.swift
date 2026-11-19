import Foundation

/// Deterministic 10 ms media clock. Caller supplies local monotonic time.
/// Missing packets advance as silence; late packets cannot hold the stream up.
public struct RelayDeadlinePlayout: Sendable {
    public enum Admission: Equatable { case accepted, duplicate, late, resynchronized }
    public struct Output: Sendable {
        public let packet: RelayPacket
        public let concealed: Bool
    }
    public let targetPackets: Int
    public let capacity: Int
    public let intervalNanoseconds: UInt64 = 10_000_000
    private let silence: Data
    private var packets: [UInt32: RelayPacket] = [:]
    private var expected: UInt32?
    private var deadline: UInt64 = 0
    private var lastPlayedSequence: UInt32?
    private var consecutiveConcealed = 0
    private var recoveryCandidate: (sequence: UInt32, startedAt: UInt64, count: Int)?
    private var clock = RelayClockDiscipline()
    private let correctClockDrift: Bool
    public var clockCorrectionPPM: Double { clock.correctionPPM }
    public var queuedPackets: Int { packets.count }
    public private(set) var skippedDeadlines: UInt64 = 0

    public init(payloadBytes: Int, targetPackets: Int = 8, capacity: Int = 32,
                correctClockDrift: Bool = false) {
        precondition(payloadBytes > 0 && targetPackets > 0 && capacity > targetPackets)
        self.targetPackets = targetPackets; self.capacity = capacity
        self.correctClockDrift = correctClockDrift
        silence = Data(repeating: 0, count: payloadBytes)
    }

    public mutating func insert(_ packet: RelayPacket, now: UInt64) -> Admission {
        guard packet.type == .audio, packet.payload.count == silence.count else { return .late }
        guard let expected else {
            anchor(packet, now: now)
            return .accepted
        }
        let distance = Int32(bitPattern: packet.sequence &- expected)
        guard distance >= 0 else {
            return recoverAfterCapturePause(packet, now: now) ? .resynchronized : .late
        }
        if Int(distance) >= capacity {
            // Recover fresh audio after a long outage/clock divergence instead
            // of replaying the stale backlog. Rebuffer once for this new anchor.
            anchor(packet, now: now)
            return .resynchronized
        }
        guard packets[packet.sequence] == nil else { return .duplicate }
        recoveryCandidate = nil
        packets[packet.sequence] = packet; return .accepted
    }

    private mutating func anchor(_ packet: RelayPacket, now: UInt64) {
        packets.removeAll(keepingCapacity: true)
        expected = packet.sequence
        deadline = now + UInt64(targetPackets) * intervalNanoseconds
        packets[packet.sequence] = packet
        consecutiveConcealed = 0
        recoveryCandidate = nil
        clock.reset()
    }

    /// A paused producer may resume behind the clock that advanced through
    /// silence. Recover only after sustained starvation and observable forward
    /// progress. A delayed burst or duplicate must not immediately rewind time.
    private mutating func recoverAfterCapturePause(_ packet: RelayPacket, now: UInt64) -> Bool {
        guard consecutiveConcealed >= capacity, packets.isEmpty else { return false }
        if let lastPlayedSequence,
           Int32(bitPattern: packet.sequence &- lastPlayedSequence) <= 0 { return false }
        guard let candidate = recoveryCandidate else {
            recoveryCandidate = (packet.sequence, now, 1)
            return false
        }
        guard Int32(bitPattern: packet.sequence &- candidate.sequence) > 0 else { return false }
        let count = min(3, candidate.count + 1)
        if count >= 3, now >= candidate.startedAt,
           now - candidate.startedAt >= 2 * intervalNanoseconds {
            anchor(packet, now: now)
            return true
        }
        recoveryCandidate = (packet.sequence, candidate.startedAt, count)
        return false
    }

    public mutating func pop(now: UInt64) -> Output? {
        guard var expected, now >= deadline else { return nil }
        if now - deadline >= 4 * intervalNanoseconds {
            clock.reset()
            // A stalled worker must not dump a large catch-up burst into playback.
            let skipped = (now - deadline) / intervalNanoseconds
            expected &+= UInt32(truncatingIfNeeded: skipped)
            skippedDeadlines += skipped
            deadline += skipped * intervalNanoseconds
            packets = packets.filter { Int32(bitPattern: $0.key &- expected) >= 0 }
        }
        let packet = packets.removeValue(forKey: expected)
        if let packet {
            if correctClockDrift {
                // Sequence horizon tolerates a missing interior packet. Smooth
                // packet/timer quantization; never chase a single arrival burst.
                let horizon = packets.keys.map { Int(Int32(bitPattern: $0 &- expected)) }.max() ?? 0
                clock.update(errorPackets: Double(horizon - targetPackets), elapsedSeconds: 0.01)
            }
            lastPlayedSequence = packet.sequence
            consecutiveConcealed = 0
            recoveryCandidate = nil
        } else {
            consecutiveConcealed = min(capacity, consecutiveConcealed + 1)
            if consecutiveConcealed >= 4 { clock.reset() }
        }
        self.expected = expected &+ 1
        deadline += UInt64((Double(intervalNanoseconds) / (1 + clock.correctionPPM / 1_000_000)).rounded())
        return Output(packet: packet ?? RelayPacket(type: .audio, sequence: expected, payload: silence),
                      concealed: packet == nil)
    }
}
