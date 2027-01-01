import Foundation

/// Live-media admission policy. Owner serializes access and supplies monotonic
/// time. Pending + submitted work is bounded; overload favors fresh unsent audio.
public struct RelayMediaSendQueue: Sendable {
    private struct Entry: Sendable {
        let packet: RelayPacket
        let enqueuedAt: UInt64
    }
    public let capacity: Int
    public let maximumPendingAgeNanoseconds: UInt64
    private var budget: RelayAudioSendBudget
    private var pending: [Entry] = []
    #if DEBUG
    package var dispatchTrace: RelayPacketDispatch?
    #endif
    public var pendingCount: Int { pending.count }
    public var inFlightCount: Int { budget.count }
    public var count: Int { pending.count + budget.count }

    public init(capacity: Int = 12, maximumInFlight: Int = 4,
                maximumPendingAgeNanoseconds: UInt64 = 80_000_000) {
        precondition(capacity >= maximumInFlight && maximumInFlight > 0)
        precondition(maximumPendingAgeNanoseconds > 0)
        self.capacity = capacity
        self.maximumPendingAgeNanoseconds = maximumPendingAgeNanoseconds
        budget = RelayAudioSendBudget(limit: maximumInFlight)
        pending.reserveCapacity(capacity)
    }

    /// Returns expired, invalid or capacity-evicted packet count. Submission
    /// pressure alone does not drop a valid batch that fits the total capacity.
    @discardableResult
    public mutating func enqueue(_ packets: [RelayPacket], now: UInt64) -> Int {
        var dropped = discardExpired(now: now)
        for packet in packets {
            #if DEBUG
            dispatchTrace?.record(packet.sequence, .pending)
            #endif
            guard packet.type == .audio, !packet.payload.isEmpty,
                  packet.payload.count <= RelayMediaDatagram.maximumPacketBytes else {
                #if DEBUG
                dispatchTrace?.record(packet.sequence, .invalid)
                #endif
                dropped += 1; continue
            }
            if count == capacity {
                dropped += 1
                #if DEBUG
                dispatchTrace?.record(pending.first?.packet.sequence ?? packet.sequence, .evicted)
                #endif
                guard !pending.isEmpty else { continue }
                pending.removeFirst()
            }
            pending.append(Entry(packet: packet, enqueuedAt: now))
        }
        return dropped
    }

    @discardableResult
    public mutating func discardExpired(now: UInt64) -> Int {
        let previous = pending.count
        pending.removeAll { entry in
            let expired = now >= entry.enqueuedAt && now - entry.enqueuedAt >= maximumPendingAgeNanoseconds
            #if DEBUG
            if expired { dispatchTrace?.record(entry.packet.sequence, .queueExpired) }
            #endif
            return expired
        }
        return previous - pending.count
    }

    /// Caller expires pending work immediately before requesting a submission.
    public mutating func nextSubmission() -> (token: UUID, packet: RelayPacket)? {
        nextTimedSubmission().map { ($0.token, $0.packet) }
    }

    package mutating func nextTimedSubmission() -> (token: UUID, packet: RelayPacket, enqueuedAt: UInt64)? {
        guard !pending.isEmpty, let token = budget.reserve() else { return nil }
        let entry = pending.removeFirst()
        #if DEBUG
        dispatchTrace?.record(entry.packet.sequence, .inFlight)
        #endif
        return (token, entry.packet, entry.enqueuedAt)
    }

    public mutating func complete(_ token: UUID) { budget.complete(token) }
    public mutating func reset() {
        pending.removeAll(keepingCapacity: true)
        budget.reset()
    }
}
