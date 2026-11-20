import SwiftUI
import AppKit
import RelayCore

struct ContentView: View {
    @State private var transport = RelayTransport(audioPlayer: RelayAudioPlayer())
    @State private var connected = false
    @State private var sharing = false
    @State private var starting = false
    @State private var configured = false
    @State private var remotePlaybackStatus: String?
    @State private var peerStatus = "Open Relay on your iPhone to connect"
    @State private var serverStatus = "Starting nearby discovery…"
    @State private var pairingCode = ""
    @State private var errorMessage: String?
    @State private var reportURL: URL?
    @State private var showPairing = false
    @State private var confirmResetPairing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 12) {
                    Image(systemName: "hifispeaker.fill").font(.largeTitle).foregroundStyle(.tint)
                    VStack(alignment: .leading) {
                        Text("Relay").font(.largeTitle.bold())
                        Text("Your Mac. Your sound. Your iPhone.").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(sharing ? "Sharing Mac audio" : connected ? "iPhone ready" : "Connect your iPhone",
                              systemImage: sharing ? "waveform" : "iphone")
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(peerStatus).foregroundStyle(.secondary)
                        Button {
                            errorMessage = nil
                            if sharing || starting {
                                transport.stopMacTestFixture()
                                sharing = false; starting = false
                            } else {
                                starting = true
                                transport.startSystemAudio { result in
                                    starting = false
                                    switch result {
                                    case .success: sharing = true
                                    case .failure(let error):
                                        sharing = false
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            }
                        } label: {
                            Label(starting ? "Cancel Starting" : sharing ? "Stop Sharing" : "Share Mac Audio",
                                  systemImage: sharing || starting ? "stop.fill" : "play.fill")
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!connected)
                        if starting { ProgressView("Requesting capture access and starting audio…") }
                        if let remotePlaybackStatus { Text(remotePlaybackStatus).font(.callout) }
                        Text("Play music or a video on your Mac, then listen on your iPhone. Allow System Audio Recording when macOS asks. Relay captures audio only.")
                            .font(.callout).foregroundStyle(.secondary)
                        if connected {
                            Button("Disconnect iPhone", role: .destructive) { transport.disconnectPeer() }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                if let errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Sharing needs attention", systemImage: "exclamationmark.triangle.fill").font(.headline)
                        Text(errorMessage).textSelection(.enabled)
                        Button("Open Capture Permissions") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Text("In Privacy & Security → Screen & System Audio Recording, allow Relay under system audio. Restart Relay after changing access.").font(.caption)
                    }.padding().background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                DisclosureGroup("Pair an iPhone", isExpanded: $showPairing) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Keep both devices on the same Wi-Fi. In Relay on your iPhone, choose Scan Mac QR Code. Pairing is saved for next time.")
                        if !pairingCode.isEmpty { RelayPairingQRCode(code: pairingCode) }
                        Text("This QR code grants access to your Relay Mac. Show it only to an iPhone you trust.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(pairingCode.isEmpty ? "Preparing pairing…" : pairingCode)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        HStack {
                            Button("Copy Pairing Code") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(pairingCode, forType: .string)
                            }.disabled(pairingCode.isEmpty)
                            Button("Reset Pairing", role: .destructive) { confirmResetPairing = true }
                        }
                    }.padding(.top, 8)
                }
                if !connected {
                    Text(serverStatus).font(.caption).foregroundStyle(.secondary)
                    Button("Retry Nearby Discovery") { transport.startServer() }
                }
                DisclosureGroup("Diagnostics") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Test build: \(RelayBuildIdentity.current)").font(.caption).textSelection(.enabled)
                        Text(serverStatus).font(.caption).textSelection(.enabled)
                        Button("Export Metrics") { reportURL = transport.exportMetricsReport() }
                        if let reportURL { ShareLink("Share Metrics Report", item: reportURL) }
                        Text("While sharing, captured Mac audio plays on your iPhone and is silenced on the Mac. Stop sharing to restore Mac playback. Relay does not add an output device to Sound settings; movie lip-sync still needs evaluation.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 8)
                }
                DisclosureGroup("iPhone playback controls") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pause on your iPhone also tries to pause VLC, Chrome video/audio and Music. Other sources stay muted while listening is paused.")
                        Text("Allow Relay to control these apps when macOS asks. For Chrome, enable View → Developer → Allow JavaScript from Apple Events if you want webpage playback controls.")
                        Text("Resume only targets playback Relay paused. If you change the track, tab or playback position, resume that source on your Mac. Stopping sharing leaves paused players paused.")
                        Button("Open Automation Permissions") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }.font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                }
            }.padding(28).frame(maxWidth: 620)
        }
        .frame(minWidth: 480, minHeight: 600)
        .confirmationDialog("Reset pairing for this Mac?", isPresented: $confirmResetPairing) {
            Button("Reset Pairing and Disconnect", role: .destructive) { transport.rotatePairingCode() }
        } message: {
            Text("All previously paired iPhones will need the new code. Any current sharing session will stop and Mac sound will return.")
        }
        .onAppear {
            guard !configured else { return }
            configured = true
            transport.onServerStatus = { serverStatus = $0 }
            transport.onConnectionStatus = { peerStatus = $0 }
            transport.onPeerReady = { connected = $0 }
            transport.onPairingCode = { pairingCode = $0 ?? "" }
            transport.onSharingError = { errorMessage = $0 }
            transport.onRemotePlaybackStatus = { remotePlaybackStatus = $0 }
            transport.onMacOutgoingAudioStreamState = { active, _ in sharing = active }
            transport.startServer()
        }
    }
}
