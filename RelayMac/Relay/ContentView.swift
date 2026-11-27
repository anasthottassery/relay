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
    @State private var panel: Panel?
    @State private var confirmResetPairing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private enum Panel: String, Identifiable {
        case pairing = "Pair an iPhone", settings = "Settings", diagnostics = "Diagnostics"
        var id: String { rawValue }
    }
    private var statusTitle: String {
        starting ? "Starting audio sharing" : sharing ? "Sharing with your iPhone" : connected ? "Connected to your iPhone" : "Not connected"
    }
    private var statusDetail: String {
        if starting { return "Allow System Audio Recording if macOS asks." }
        if sharing { return "Your Mac is muted. Adjust listening volume on your iPhone." }
        if connected { return "Ready. Start sharing to listen on your iPhone." }
        return "Open Relay on your iPhone. Keep both devices on the same local network."
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 12) {
                    Image(systemName: sharing ? "hifispeaker.fill" : "laptopcomputer.and.iphone")
                        .font(.system(size: 44)).foregroundStyle(.tint).accessibilityHidden(true)
                    Text(statusTitle).font(.title2.bold()).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                    Text(statusDetail).foregroundStyle(.secondary).contentTransition(.opacity)
                    if connected || starting {
                        Button(action: toggleSharing) {
                            Label(starting ? "Cancel Starting" : sharing ? "Stop Sharing" : "Share Mac Audio",
                                  systemImage: sharing || starting ? "stop.fill" : "play.fill")
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                            .accessibilityIdentifier("relay.mac.sharing")
                    }
                    if starting { ProgressView("Starting…").controlSize(.small) }
                    if sharing, let remotePlaybackStatus {
                        Text(remotePlaybackStatus).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 20)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: statusTitle)
                if let errorMessage {
                    card {
                        Label("Sharing needs attention", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
                        Text(errorMessage).textSelection(.enabled)
                        Button("Open Capture Permissions") { openPermissions("Privacy_ScreenCapture") }
                        Text("Allow Relay in Privacy & Security → Screen & System Audio Recording. Restart Relay after changing access.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Devices").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    if connected {
                        Text("Connected").font(.subheadline).foregroundStyle(.secondary)
                        card {
                            HStack(spacing: 14) {
                                Image(systemName: "iphone").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Your iPhone").font(.headline)
                                    Text(sharing ? "Receiving Mac audio" : "Ready to listen").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Disconnect") { transport.disconnectPeer() }
                            }
                        }
                    } else {
                        card {
                            Label("Connect from your iPhone", systemImage: "iphone").font(.headline)
                            Text("Choose this Mac in Relay on your iPhone. For a new pairing, tap + here to show the QR code.")
                                .foregroundStyle(.secondary)
                            Button("Retry Nearby Discovery") { transport.retryServer() }
                            Text(serverStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }.padding(28).frame(maxWidth: 680).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 480, minHeight: 520)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Pair an iPhone", systemImage: "qrcode") { panel = .pairing }
                    Button("Settings", systemImage: "gearshape") { panel = .settings }
                    #if DEBUG
                    Button("Diagnostics", systemImage: "chart.bar") { panel = .diagnostics }
                    #endif
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More options")
            }
        }
        .safeAreaInset(edge: .bottom, alignment: .trailing) {
            Button { panel = .pairing } label: {
                Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 48, height: 48)
            }
            .modifier(RelayMacGlassControl(reduceTransparency: reduceTransparency))
            .accessibilityLabel("Pair an iPhone").help("Show pairing QR code")
            .padding(.trailing, 28).padding(.bottom, 16)
        }
        .sheet(item: $panel) { panel in
            VStack(spacing: 0) {
                HStack {
                    Text(panel.rawValue).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { self.panel = nil }.keyboardShortcut(.cancelAction)
                }.padding(24)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch panel {
                        case .pairing: pairingContent
                        case .settings: settingsContent
                        case .diagnostics: diagnosticsContent
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }
            }.frame(width: 480, height: 560)
            .confirmationDialog("Reset pairing for this Mac?", isPresented: $confirmResetPairing) {
                Button("Reset Pairing and Disconnect", role: .destructive) { transport.rotatePairingCode() }
            } message: {
                Text("All previously paired iPhones will need the new code. Sharing will stop and Mac sound will return.")
            }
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
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 20))
    }
    private func toggleSharing() {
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
                case .failure(let error): sharing = false; errorMessage = error.localizedDescription
                }
            }
        }
    }
    private func openPermissions(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) { NSWorkspace.shared.open(url) }
    }
    private var pairingContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("In Relay on your iPhone, tap + and scan this code. Keep both devices on the same local network.")
            if !pairingCode.isEmpty {
                RelayPairingQRCode(code: pairingCode).frame(maxWidth: .infinity)
            } else { ProgressView("Preparing pairing…") }
            Text("Show this code only to an iPhone you trust. Pairing is saved for next time.").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Enter a code instead") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(pairingCode).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Copy Pairing Code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(pairingCode, forType: .string)
                    }.disabled(pairingCode.isEmpty)
                }.padding(.top, 12)
            }
            Button("Reset Pairing…", role: .destructive) { confirmResetPairing = true }
        }
    }
    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            card {
                Text("Audio permissions").font(.headline)
                Text("Relay captures system audio only. While sharing, Mac output is silenced; Stop Sharing restores it.")
                Button("Open Capture Permissions") { openPermissions("Privacy_ScreenCapture") }
            }
            card {
                Text("iPhone playback controls").font(.headline)
                Text("Pause on your iPhone tries to pause VLC, Chrome video/audio and Music. Unsupported sources stay muted while listening is paused.")
                Text("Allow Relay to control these apps when macOS asks. In Chrome, enable View → Developer → Allow JavaScript from Apple Events.")
                Text("Resume only targets playback Relay paused. If you change the track, tab or playback position, resume on your Mac. Stopping sharing leaves paused players paused.")
                Button("Open Automation Permissions") { openPermissions("Privacy_Automation") }
            }
            Text("Relay does not add an output device to Sound settings. Movie lip-sync still needs evaluation.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var diagnosticsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Build: \(RelayBuildIdentity.current)").textSelection(.enabled)
            Text(serverStatus).textSelection(.enabled)
            Text(peerStatus).textSelection(.enabled)
            Button("Export Metrics") { reportURL = transport.exportMetricsReport() }
            if let reportURL { ShareLink("Share Metrics Report", item: reportURL) }
        }
    }
}

private struct RelayMacGlassControl: ViewModifier {
    let reduceTransparency: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            content.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            content.buttonStyle(.bordered).background(Color(nsColor: .controlBackgroundColor), in: Circle())
        }
    }
}
