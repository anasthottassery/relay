import Foundation

/// Owned by the transport queue. Tokens make completion idempotent and prevent
/// callbacks from a previous connection from consuming a new connection's budget.
public struct RelayAudioSendBudget: Sendable {
    public let limit: Int
    private var outstanding: Set<UUID> = []
    public var count: Int { outstanding.count }

    public init(limit: Int = 12) {
        precondition(limit > 0)
        self.limit = limit
    }

    public mutating func reserve() -> UUID? {
        guard count < limit else { return nil }
        let token = UUID()
        outstanding.insert(token)
        return token
    }

    public mutating func complete(_ token: UUID) {
        outstanding.remove(token)
    }

    public mutating func reset() {
        outstanding.removeAll(keepingCapacity: true)
    }
}
