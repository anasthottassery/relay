import SwiftUI
import Combine
import AppKit

@MainActor final class RelayMacModel: ObservableObject {
    let transport = RelayTransport(audioPlayer: RelayAudioPlayer())
    @Published var connected = false
    @Published var sharing = false
    @Published var starting = false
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
            transport.onPeerReady = { [weak self] in self?.connected = $0 }
            transport.onPairingCode = { [weak self] in self?.pairingCode = $0 ?? "" }
            transport.onSharingError = { [weak self] in self?.errorMessage = $0 }
            transport.onRemotePlaybackStatus = { [weak self] in self?.remotePlaybackStatus = $0 }
            transport.onMacOutgoingAudioStreamState = { [weak self] active, _ in self?.sharing = active }
            transport.startServer()
    }
    func toggleSharing() {
        errorMessage = nil
        if sharing || starting {
            transport.stopMacTestFixture()
            sharing = false; starting = false
        } else {
            guard connected else { return }
            starting = true
            transport.startSystemAudio { [weak self] result in
                guard let self else { return }
                self.starting = false
                switch result {
                case .success: self.sharing = true
                case .failure(let error): self.sharing = false; self.errorMessage = error.localizedDescription
                }
            }
        }
    }
    func quit() { transport.stopMacTestFixture(); transport.disconnectPeer(); NSApp.terminate(nil) }
}
