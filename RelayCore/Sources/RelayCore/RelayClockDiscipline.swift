import Foundation

/// Slow occupancy feedback, not a network latency or physical clock estimator.
/// Positive correction consumes faster. Caller supplies elapsed media time.
public struct RelayClockDiscipline: Sendable {
    public private(set) var correctionPPM: Double = 0
    private var filteredError: Double = 0
    public init() {}

    @discardableResult
    public mutating func update(errorPackets: Double, elapsedSeconds: Double) -> Double {
        guard errorPackets.isFinite, elapsedSeconds.isFinite, elapsedSeconds > 0 else { return correctionPPM }
        let elapsed = min(elapsedSeconds, 0.1)
        filteredError += elapsed / (2 + elapsed) * (errorPackets - filteredError)
        let desired = max(-2000, min(2000, filteredError * 1000))
        let step = 250 * elapsed
        correctionPPM += max(-step, min(step, desired - correctionPPM))
        return correctionPPM
    }

    public mutating func reset() { self = Self() }
}
