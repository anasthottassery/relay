import Foundation

/// Bounded retries with identity: cancellation invalidates already-enqueued work.
/// Reset on explicit retry or a successfully validated peer, not mere TCP readiness.
public struct RelayListenerRetryPolicy: Sendable {
    public private(set) var attemptCount = 0
    private var pendingID: UUID?
    public init() {}
    public mutating func schedule() -> (id: UUID, delaySeconds: Int)? {
        guard pendingID == nil, attemptCount < 3 else { return nil }
        let id = UUID()
        pendingID = id
        let delay = 1 << attemptCount
        attemptCount += 1
        return (id, delay)
    }
    public mutating func consume(_ id: UUID) -> Bool {
        guard pendingID == id else { return false }
        pendingID = nil
        return true
    }
    public mutating func reset() { self = Self() }
}
