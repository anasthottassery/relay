import SwiftUI
import AppKit
import RelayCore

struct ContentView: View {
    @ObservedObject var model: RelayMacModel
    var closeWindow: () -> Void = {}
    @State private var panel: Panel?
    @State private var confirmResetPairing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private enum Panel: String, Identifiable {
        case pairing = "Pair an iPhone", manual = "Manual pairing", settings = "Settings", diagnostics = "Diagnostics"
        var id: String { rawValue }
    }
    private var statusTitle: String {
        model.starting ? "Starting audio sharing" : model.sharing ? "Sharing with your iPhone" : model.connected ? "Connected to your iPhone" : "Not connected"
    }
    private var statusDetail: String {
        if model.starting { return "Allow System Audio Recording if macOS asks." }
        if model.sharing { return "Your Mac is muted. Adjust listening volume on your iPhone." }
        if model.connected { return "Ready. Start sharing to listen on your iPhone." }
        return "Open Relay on your iPhone. Keep both devices on the same local network."
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                HStack {
                    Button("Pair iPhone", systemImage: "qrcode") { panel = .pairing }
                    Button("Settings", systemImage: "gearshape") { panel = .settings }
                    #if DEBUG
                    Button("Diagnostics", systemImage: "chart.bar") { panel = .diagnostics }
                    #endif
                    Spacer(minLength: 0)
                }

                VStack(spacing: 12) {
                    Image(systemName: model.sharing ? "hifispeaker.fill" : "laptopcomputer.and.iphone")
                        .font(.system(size: 44)).foregroundStyle(.tint).accessibilityHidden(true)
                    Text(statusTitle).font(.title2.bold()).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                    Text(statusDetail).foregroundStyle(.secondary).contentTransition(.opacity)
                    if model.connected || model.starting {
                        Button(action: toggleSharing) {
                            Label(model.starting ? "Cancel Starting" : model.sharing ? "Stop Sharing" : "Share Mac Audio",
                                  systemImage: model.sharing || model.starting ? "stop.fill" : "play.fill")
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                            .accessibilityIdentifier("relay.mac.sharing")
                    }
                    if model.starting { ProgressView("Starting…").controlSize(.small) }
                    if model.sharing, let remotePlaybackStatus = model.remotePlaybackStatus {
                        Text(remotePlaybackStatus).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 20)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: statusTitle)
                if let errorMessage = model.errorMessage {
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
                    if model.connected {
                        Text("Connected").font(.subheadline).foregroundStyle(.secondary)
                        card {
                            HStack(spacing: 14) {
                                Image(systemName: "iphone").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Your iPhone").font(.headline)
                                    Text(model.sharing ? "Receiving Mac audio" : "Ready to listen").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Disconnect") { model.transport.disconnectPeer() }
                            }
                        }
                    } else {
                        card {
                            Label("Connect from your iPhone", systemImage: "iphone").font(.headline)
                            Text("Choose this Mac in Relay on your iPhone. For a new pairing, choose Pair iPhone to show the QR code.")
                                .foregroundStyle(.secondary)
                            Button("Retry Nearby Discovery") { model.transport.retryServer() }
                            Text(model.serverStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }.padding(28).frame(maxWidth: 680).frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 420, minHeight: 420)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Quit Relay", action: model.quit)
                Spacer()
                Button("Close Window", action: closeWindow).keyboardShortcut("w")
            }.padding(16).background(Color(nsColor: .windowBackgroundColor))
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
                        case .manual: manualPairingContent
                        case .settings: settingsContent
                        case .diagnostics: diagnosticsContent
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }
            }.frame(width: 480, height: 560)
            .confirmationDialog("Reset pairing for this Mac?", isPresented: $confirmResetPairing) {
                Button("Reset Pairing and Disconnect", role: .destructive) { model.transport.rotatePairingCode() }
            } message: {
                Text("All previously paired iPhones will need the new code. Sharing will stop and Mac sound will return.")
            }
        }
        .onAppear { presentRequestedPanel() }
        .onChange(of: model.requestedPanel) { _, _ in presentRequestedPanel() }
    }
    private func presentRequestedPanel() {
        if let request = model.requestedPanel { panel = Panel(rawValue: request); model.requestedPanel = nil }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 20))
    }
    private func toggleSharing() { model.toggleSharing() }
    private func openPermissions(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) { NSWorkspace.shared.open(url) }
    }
    private var pairingContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("In Relay on your iPhone, tap + and scan this code. Keep both devices on the same local network.")
            if !model.pairingCode.isEmpty {
                RelayPairingQRCode(code: model.pairingCode).frame(maxWidth: .infinity)
            } else { ProgressView("Preparing pairing…") }
            Text("Show this code only to an iPhone you trust. Pairing is saved for next time.").font(.caption).foregroundStyle(.secondary)
            Button("Enter a code instead", systemImage: "keyboard") { panel = .manual }
            Button("Reset Pairing…", role: .destructive) { confirmResetPairing = true }
        }
    }
    private var manualPairingContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("On your iPhone, open the scanner’s keyboard button and enter this code.")
            Text(model.pairingCode).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Button("Copy Pairing Code") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.pairingCode, forType: .string)
            }.disabled(model.pairingCode.isEmpty)
            Button("Back to QR Code") { panel = .pairing }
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
            Text(model.serverStatus).textSelection(.enabled)
            Text(model.peerStatus).textSelection(.enabled)
            Button("Export Metrics") { model.reportURL = model.transport.exportMetricsReport() }
            if let reportURL = model.reportURL { ShareLink("Share Metrics Report", item: reportURL) }
        }
    }
}
