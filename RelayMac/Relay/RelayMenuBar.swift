import SwiftUI
import AppKit

struct RelayMenuBar: View {
    @ObservedObject var model: RelayMacModel
    var openDetails: (String?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Relay").font(.headline)
                Spacer()
                Text(model.sharing ? (model.listeningPaused ? "Paused" : "On") : "Off").foregroundStyle(.secondary)
            }
            Button(action: model.toggleListening) {
                VStack(spacing: 10) {
                    Image("RelayLogo").renderingMode(.template).resizable().scaledToFit().frame(width: 60, height: 60)
                        .opacity(model.sharing && !model.listeningPaused ? 1 : 0.55)
                        .scaleEffect(model.sharing && !model.listeningPaused ? 1.06 : 1)
                    Text(model.listeningActionTitle)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }.buttonStyle(.plain).disabled((!model.connected && !model.starting) || model.changingListening)
                .accessibilityLabel(model.listeningActionTitle)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.sharing && !model.listeningPaused)
            if model.starting { ProgressView("Starting…").controlSize(.small) }
            Text(model.connected ? "\(model.receiverName ?? "iPhone") connected" : "Choose an available iPhone below.").font(.caption).foregroundStyle(.secondary)
            if let error = model.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
            if model.sharing { Button("Stop Sharing", action: model.toggleSharing) }
            Divider()
            Text("Available devices").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if model.availableReceivers.isEmpty {
                Text(model.receiverDiscoveryStatus).font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.availableReceivers) { device in
                            Button { model.connectReceiver(device) } label: {
                                HStack {
                                    Image(systemName: "iphone")
                                    Text(device.name).lineLimit(1)
                                    Spacer()
                                    if model.connectingReceiver == device.id { ProgressView().controlSize(.small) }
                                    else { Text("Connect").font(.caption) }
                                }
                            }.disabled(model.connected || model.connectingReceiver != nil)
                        }
                    }
                }.frame(height: min(CGFloat(model.availableReceivers.count) * 34, 136))
            }
            if model.connectingReceiver != nil { Text("Waiting for the iPhone to connect…").font(.caption) }
            else { Button("Refresh devices", action: model.refreshReceivers).font(.caption) }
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
        openDetails(panel)
    }
}
