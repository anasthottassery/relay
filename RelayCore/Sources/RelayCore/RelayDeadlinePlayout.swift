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
    public var queuedPackets: Int { packets.count }
    public private(set) var skippedDeadlines: UInt64 = 0

    public init(payloadBytes: Int, targetPackets: Int = 8, capacity: Int = 32) {
        precondition(payloadBytes > 0 && targetPackets > 0 && capacity > targetPackets)
        self.targetPackets = targetPackets; self.capacity = capacity
        silence = Data(repeating: 0, count: payloadBytes)
    }

    public mutating func insert(_ packet: RelayPacket, now: UInt64) -> Admission {
        guard packet.type == .audio, packet.payload.count == silence.count else { return .late }
        guard let expected else {
            self.expected = packet.sequence
            deadline = now + UInt64(targetPackets) * intervalNanoseconds
            packets[packet.sequence] = packet; return .accepted
        }
        let distance = Int32(bitPattern: packet.sequence &- expected)
        guard distance >= 0 else { return .late }
        if Int(distance) >= capacity {
            // Recover fresh audio after a long outage/clock divergence instead
            // of replaying the stale backlog. Rebuffer once for this new anchor.
            packets.removeAll(keepingCapacity: true)
            self.expected = packet.sequence
            deadline = now + UInt64(targetPackets) * intervalNanoseconds
            packets[packet.sequence] = packet; return .resynchronized
        }
        guard packets[packet.sequence] == nil else { return .duplicate }
        packets[packet.sequence] = packet; return .accepted
    }

    public mutating func pop(now: UInt64) -> Output? {
        guard var expected, now >= deadline else { return nil }
        if now - deadline >= 4 * intervalNanoseconds {
            // A stalled worker must not dump a large catch-up burst into playback.
            let skipped = (now - deadline) / intervalNanoseconds
            expected &+= UInt32(truncatingIfNeeded: skipped)
            skippedDeadlines += skipped
            deadline += skipped * intervalNanoseconds
            packets = packets.filter { Int32(bitPattern: $0.key &- expected) >= 0 }
        }
        let packet = packets.removeValue(forKey: expected)
        self.expected = expected &+ 1
        deadline += intervalNanoseconds
        return Output(packet: packet ?? RelayPacket(type: .audio, sequence: expected, payload: silence),
                      concealed: packet == nil)
    }
}
