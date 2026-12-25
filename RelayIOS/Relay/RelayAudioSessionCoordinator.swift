import AVFoundation
import Foundation

/// Keeps the shared iOS audio session active while either capture or Relay playback
/// is in use. This prevents stopping one direction from deactivating the other.
nonisolated final class RelayAudioSessionCoordinator: @unchecked Sendable {
    static let shared = RelayAudioSessionCoordinator()

    private let lock = NSLock()
    private var captureLeaseCount = 0
    private var playbackLeaseCount = 0
    private var previousIOPreference: TimeInterval?

    private init() {}

    func acquireCapture() throws {
        try acquire(capturing: true) { captureLeaseCount += 1 }
    }

    func acquirePlayback(preferredIO: TimeInterval? = nil) throws {
        try acquire(capturing: false, preferredIO: preferredIO) { playbackLeaseCount += 1 }
    }

    func releaseCapture() {
        release { captureLeaseCount = max(0, captureLeaseCount - 1) }
    }

    func releasePlayback() {
        release { playbackLeaseCount = max(0, playbackLeaseCount - 1) }
    }

    private func acquire(capturing: Bool, preferredIO: TimeInterval? = nil, updateCount: () -> Void) throws {
        lock.lock()
        defer { lock.unlock() }

        let session = AVAudioSession.sharedInstance()
        if capturing || captureLeaseCount == 0 {
            try session.setCategory(
                capturing ? .playAndRecord : .playback,
                mode: .default,
                options: capturing ? [.defaultToSpeaker] : []
            )
        }
        // Only the first lease may request a different device quantum. An
        // unsupported preference must never prevent playback on a route.
        let firstLease = captureLeaseCount + playbackLeaseCount == 0
        if firstLease, let preferredIO {
            let old = session.preferredIOBufferDuration
            if (try? session.setPreferredIOBufferDuration(preferredIO)) != nil {
                previousIOPreference = old
            }
        }
        // Lease counts describe our owners, not the OS session's active state.
        // An interruption can deactivate it while another owner still has a lease.
        // Every explicit acquisition asks iOS; a higher-priority call can refuse.
        do {
            try session.setActive(true)
            updateCount()
        } catch {
            if firstLease { restoreIOPreference() }
            throw error
        }
    }

    private func release(updateCount: () -> Void) {
        lock.lock()
        defer { lock.unlock() }

        updateCount()
        if captureLeaseCount == 0, playbackLeaseCount > 0 {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        }
        guard captureLeaseCount + playbackLeaseCount == 0 else { return }
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: [.notifyOthersOnDeactivation]
        )
        restoreIOPreference()
    }

    private func restoreIOPreference() {
        guard let previousIOPreference else { return }
        try? AVAudioSession.sharedInstance().setPreferredIOBufferDuration(previousIOPreference)
        self.previousIOPreference = nil
    }
}
