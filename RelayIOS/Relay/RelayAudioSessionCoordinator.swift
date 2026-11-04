import AVFoundation
import Foundation

/// Keeps the shared iOS audio session active while either capture or Relay playback
/// is in use. This prevents stopping one direction from deactivating the other.
final class RelayAudioSessionCoordinator {
    static let shared = RelayAudioSessionCoordinator()

    private let lock = NSLock()
    private var captureLeaseCount = 0
    private var playbackLeaseCount = 0

    private init() {}

    func acquireCapture() throws {
        try acquire { captureLeaseCount += 1 }
    }

    func acquirePlayback() throws {
        try acquire { playbackLeaseCount += 1 }
    }

    func releaseCapture() {
        release { captureLeaseCount = max(0, captureLeaseCount - 1) }
    }

    func releasePlayback() {
        release { playbackLeaseCount = max(0, playbackLeaseCount - 1) }
    }

    private func acquire(updateCount: () -> Void) throws {
        lock.lock()
        defer { lock.unlock() }

        let session = AVAudioSession.sharedInstance()
        if captureLeaseCount + playbackLeaseCount == 0 {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.defaultToSpeaker]
            )
            try session.setActive(true)
        }
        updateCount()
    }

    private func release(updateCount: () -> Void) {
        lock.lock()
        defer { lock.unlock() }

        updateCount()
        guard captureLeaseCount + playbackLeaseCount == 0 else { return }
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: [.notifyOthersOnDeactivation]
        )
    }
}
