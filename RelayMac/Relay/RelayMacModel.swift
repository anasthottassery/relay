import SwiftUI
import Combine
import AppKit

@MainActor final class RelayMacModel: ObservableObject {
    let transport = RelayTransport(audioPlayer: RelayAudioPlayer())
    @Published var connected = false
    @Published var sharing = false
    @Published var starting = false
    @Published private(set) var listeningPaused = false
    @Published private(set) var changingListening = false
    private var requestedPause: Bool?
    private var listeningTimeout: Task<Void, Never>?

    var listeningActionTitle: String {
        if changingListening { return "Waiting for iPhone…" }
        if starting { return "Cancel Starting" }
        return sharing ? (listeningPaused ? "Resume Listening" : "Pause Listening") : "Share Mac Audio"
    }

    func toggleListening() {
        guard connected, !changingListening else { return }
        guard sharing else { toggleSharing(); return }
        errorMessage = nil
        changingListening = true
        requestedPause = !listeningPaused
        guard transport.requestListeningPaused(!listeningPaused) else {
            finishListeningRequest()
            errorMessage = "No active iPhone stream. Start sharing again."
            return
        }
        // Report actual receiver state only. Old clients ignore this request.
        listeningTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self else { return }
            self.requestedPause = nil
            self.changingListening = false
            self.errorMessage = "The iPhone did not confirm playback. Check Relay on the phone and update both apps."
        }
    }

    private func finishListeningRequest() {
        listeningTimeout?.cancel(); listeningTimeout = nil
        changingListening = false
        requestedPause = nil
    }
    private var configured = false
    @Published var remotePlaybackStatus: String?
    @Published var peerStatus = "Open Relay on your iPhone to connect"
    @Published var serverStatus = "Starting nearby discovery…"
    @Published var pairingCode = ""
    @Published var errorMessage: String?
    @Published var reportURL: URL?
    @Published var requestedPanel: String?
    func start() {
            guard !configured else { return }
            configured = true
            transport.onServerStatus = { [weak self] in self?.serverStatus = $0 }
            transport.onConnectionStatus = { [weak self] in self?.peerStatus = $0 }
            transport.onPeerReady = { [weak self] ready in
                self?.connected = ready
                if !ready { self?.finishListeningRequest(); self?.listeningPaused = false }
            }
            transport.onRemoteListeningState = { [weak self] paused in
                if let wanted = self?.requestedPause, wanted != paused {
                    self?.errorMessage = "The iPhone could not change playback. Check for a call or other audio, then retry."
                }
                self?.listeningPaused = paused
                self?.finishListeningRequest()
            }
            transport.onPairingCode = { [weak self] in self?.pairingCode = $0 ?? "" }
            transport.onStartSharingRequest = { [weak self] completion in
                guard let self else { completion("Relay is closing."); return }
                self.startSharing(completion: completion)
            }
            transport.onSharingError = { [weak self] in self?.errorMessage = $0 }
            transport.onRemotePlaybackStatus = { [weak self] in self?.remotePlaybackStatus = $0 }
            transport.onMacOutgoingAudioStreamState = { [weak self] active, _ in
                self?.sharing = active
                if !active { self?.finishListeningRequest(); self?.listeningPaused = false }
            }
            transport.startServer()
    }
    func toggleSharing() {
        errorMessage = nil
        if sharing || starting {
            transport.stopMacTestFixture()
            sharing = false; starting = false
        } else {
            startSharing { _ in }
        }
    }
    private func startSharing(completion: @escaping (String?) -> Void) {
        guard connected else { completion("The iPhone is no longer connected."); return }
        guard !starting else { completion("Mac audio is already starting."); return }
        guard !sharing else { completion(nil); return }
        errorMessage = nil; starting = true
        transport.startSystemAudio { [weak self] result in
            guard let self else { completion("Relay is closing."); return }
            self.starting = false
            switch result {
            case .success: self.sharing = true; completion(nil)
            case .failure(let error):
                self.sharing = false; self.errorMessage = error.localizedDescription
                completion(error.localizedDescription)
            }
        }
    }
    func quit() { transport.stopMacTestFixture(); transport.disconnectPeer(); NSApp.terminate(nil) }
}
