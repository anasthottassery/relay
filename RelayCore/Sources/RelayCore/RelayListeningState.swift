/// Playback intent is separate from the lifetime of the paired connection.
public struct RelayListeningState: Equatable, Sendable {
    public enum Phase: String, Sendable { case stopped, playing, paused }
    public enum PauseReason: String, Sendable { case user, interruption, otherAudio, routeChanged, audioUnavailable }
    public private(set) var phase: Phase = .stopped
    public private(set) var reason: PauseReason?
    public private(set) var interruptionActive = false
    private var manuallyPaused = false
    public var canResume: Bool { phase == .paused && !interruptionActive }
    public init() {}

    public mutating func start() { self = Self(); phase = .playing }
    public mutating func stop() { self = Self() }
    public mutating func pause(reason: PauseReason = .user) {
        guard phase != .stopped else { return }
        manuallyPaused = true; phase = .paused; self.reason = reason
    }
    public mutating func resume() {
        guard canResume else { return }
        manuallyPaused = false; phase = .playing; reason = nil
    }
    public mutating func interruptionBegan() {
        guard phase != .stopped else { return }
        interruptionActive = true; phase = .paused
        if !manuallyPaused { reason = .interruption }
    }
    public mutating func interruptionEnded(shouldResume: Bool) {
        guard phase != .stopped, interruptionActive else { return }
        interruptionActive = false
        if !manuallyPaused && shouldResume { phase = .playing; reason = nil }
        else if !manuallyPaused { reason = .otherAudio }
    }
}
