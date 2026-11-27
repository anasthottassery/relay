import SwiftUI
import AppKit

struct RelayMenuBarIcon: View {
    @ObservedObject var model: RelayMacModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image("RelayLogo").resizable().scaledToFit().frame(width: 20, height: 20)
            .opacity(model.sharing ? 1 : 0.55)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.sharing)
            .accessibilityLabel(model.sharing ? "Relay sharing on" : "Relay sharing off")
    }
}

struct RelayMenuBar: View {
    @ObservedObject var model: RelayMacModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Relay").font(.headline)
                Spacer()
                Text(model.sharing ? "On" : "Off").foregroundStyle(.secondary)
            }
            Button(action: model.toggleSharing) {
                VStack(spacing: 10) {
                    Image("RelayLogo").resizable().scaledToFit().frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .opacity(model.sharing ? 1 : 0.55)
                        .scaleEffect(model.sharing ? 1.06 : 1)
                    Text(model.starting ? "Cancel Starting" : model.sharing ? "Stop Sharing" : "Share Mac Audio")
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.plain).disabled(!model.connected && !model.starting)
                .accessibilityLabel(model.sharing ? "Stop sharing Mac audio" : "Start sharing Mac audio")
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.sharing)
            if model.starting { ProgressView("Starting…").controlSize(.small) }
            Text(model.connected ? "iPhone connected" : "Connect from Relay on your iPhone.").font(.caption).foregroundStyle(.secondary)
            if let error = model.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
            Divider()
            Button("Pair an iPhone…") { show("Pair an iPhone") }
            Button("Settings…") { show("Settings") }
            Button("Open Relay") { show(nil) }
            if model.connected { Button("Disconnect iPhone") { model.transport.disconnectPeer() } }
            Divider()
            Button("Quit Relay", action: model.quit).keyboardShortcut("q")
        }.padding(18).frame(width: 280)
    }
    private func show(_ panel: String?) {
        model.requestedPanel = panel
        openWindow(id: "relay")
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class RelayAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
