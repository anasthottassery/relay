import Foundation

/// Serial-owner FIFO: a temporary full submission window queues work instead of
/// declaring a network failure. Pending + submitted packets remain bounded.
public struct RelayAudioSendQueue: Sendable {
    public let capacity: Int
    private var budget: RelayAudioSendBudget
    private var pending: [RelayPacket] = []
    public var count: Int { pending.count + budget.count }
    public var pendingCount: Int { pending.count }
    public var inFlightCount: Int { budget.count }

    public init(capacity: Int = 24, maximumInFlight: Int = 4) {
        precondition(capacity >= maximumInFlight && maximumInFlight > 0)
        self.capacity = capacity
        budget = RelayAudioSendBudget(limit: maximumInFlight)
        pending.reserveCapacity(capacity)
    }

    public mutating func enqueue(_ packet: RelayPacket) -> Bool {
        guard packet.type == .audio, count < capacity else { return false }
        pending.append(packet)
        return true
    }

    public mutating func nextSubmission() -> (token: UUID, packet: RelayPacket)? {
        guard !pending.isEmpty, let token = budget.reserve() else { return nil }
        return (token, pending.removeFirst())
    }

    public mutating func complete(_ token: UUID) { budget.complete(token) }

    /// Stop discards unsent audio; submitted bytes still belong to this connection
    /// until their callbacks arrive. They must not free slots twice on restart.
    public mutating func discardPending() { pending.removeAll(keepingCapacity: true) }

    public mutating func reset() {
        discardPending()
        budget.reset()
    }
}
