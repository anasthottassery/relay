import SwiftUI
import UniformTypeIdentifiers
import RelayCore

struct ContentView: View {
    @ObservedObject private var controlNavigation = RelayControlNavigation.shared
    @ObservedObject private var store = RelayDashboardStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(RelayCompactAudioSetting.key) private var compactAudio = RelayCompactAudioSetting.defaultValue
    @AppStorage(RelayPlaybackPriority.settingsKey) private var playbackPriority: RelayPlaybackPriority = .video
    @State private var panel: String?
    @State private var importing = false
    @State private var forgetting: RelayDashboardStore.Device?
    var body: some View {
        NavigationStack {
          ScrollViewReader { scroll in
            ScrollView {
              VStack(spacing: 20) {
                VStack(spacing: 12) {
                    Image(systemName: store.sharing == .sharing ? "hifispeaker.fill" : store.sharing == .paused ? "pause.circle" : "laptopcomputer.and.iphone")
                        .font(.system(size: typeSize.isAccessibilitySize ? 28 : 44)).foregroundStyle(.tint).accessibilityHidden(true)
                    Text(store.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        .contentTransition(.opacity)
                    Text(store.statusDetail).font(.subheadline).foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                    if let error = store.connectionError { Text(error).font(.caption).foregroundStyle(.red) }
                    if store.sharing != .idle, let status = store.sourceStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
                    if store.busy || (store.connected && store.sharing != .idle) || store.connection == .discovering {
                      VStack(spacing: 8) {
                    if store.busy { ProgressView("Connecting securely…"); Button("Cancel", action: store.disconnect) }
                    else if store.connected && store.sharing != .idle {
                        Button(store.sharing == .sharing ? "Pause listening" : "Resume listening", systemImage: store.sharing == .sharing ? "pause.fill" : "play.fill", action: store.pauseResume)
                            .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("relay.listening.pauseResume")
                            .disabled(store.sharing == .paused && !store.canResume)
                    } else if store.connection == .discovering { ProgressView("Looking for nearby Macs…").font(.caption) }
                      }
                    }
                    if store.startingSharing {
                        ProgressView("Starting Mac audio…")
                        Button("Cancel", action: store.disconnect)
                    } else if store.connected && store.sharing == .idle {
                        Button("Start listening", systemImage: "play.fill", action: store.startListening)
                            .buttonStyle(.borderedProminent)
                    } else if !store.connected && !store.busy, let previous = store.previousDevice {
                        Button("Resume on \(previous.name)", systemImage: "play.fill", action: store.resumePrevious)
                            .buttonStyle(.borderedProminent)
                        Text("Reconnects and starts Mac audio").font(.caption).foregroundStyle(.secondary)
                    }
                    if store.lowPower { Text("Low Power Mode is on").font(.caption).foregroundStyle(.secondary) }
                    if store.connected && store.selected == nil { Button("Disconnect", action: store.disconnect) }
                }.multilineTextAlignment(.center).padding(24)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.title)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.statusDetail)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.connection)
                if !store.connected || store.selected != nil || !store.devices.isEmpty || !store.peers.isEmpty {
                    Text("Devices").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                }
                VStack(spacing: 20) {
                    if let selected = store.selected, store.connected || store.busy { deviceGroup(store.connected ? "Connected" : "Connecting") { row(selected, active: true) } }
                    if !availableDevices.isEmpty || !unidentifiedPeers.isEmpty || (!store.connected && !store.busy) {
                      deviceGroup("Available") {
                        ForEach(availableDevices) { row($0) }
                        ForEach(unidentifiedPeers) { peer in
                            Button { store.connectLegacy(peer) } label: {
                                Label(peer.name.hasPrefix("Relay-") ? "Relay Mac · scan QR to identify" : peer.name, systemImage: "laptopcomputer")
                            }.disabled(store.busy || store.connected)
                        }
                        if availableDevices.isEmpty && unidentifiedPeers.isEmpty { Text("Keep Relay open on your Mac and use the same local network. Tap + to scan its code.").foregroundStyle(.secondary) }
                      }
                    }
                    if store.devices.contains(where: { !store.available($0) && !isActive($0) }) {
                        deviceGroup("Unavailable") { ForEach(store.devices.filter { !store.available($0) && !isActive($0) }) { row($0) } }
                    }
                }.id("relay.devices")
              }.padding(.horizontal, 24).padding(.bottom, 16)
            }.background(Color(uiColor: .systemGroupedBackground))
            .refreshable { store.refresh() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Settings", systemImage: "gearshape") { panel = "Settings" }
                        #if DEBUG
                        Button("Developer audio", systemImage: "waveform") { panel = "Developer audio" }
                        Button("Diagnostics", systemImage: "chart.bar") { panel = "Diagnostics" }
                        #endif
                    } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("More options")
                }
            }
            .safeAreaInset(edge: .bottom, alignment: .trailing) {
                Button(action: store.openScanner) { Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 56, height: 56) }
                    .modifier(RelayGlassControl(reduceTransparency: reduceTransparency)).accessibilityLabel("Add Mac by scanning QR code")
                    .disabled(store.connected || store.busy).padding(.trailing, 24).padding(.bottom, 8)
            }
            .sheet(isPresented: $store.showQuickConnect, onDismiss: store.dismissSuggestions) { quickConnect }
            .fullScreenCover(isPresented: $store.showScanner) { RelayScannerScreen(store: store) }
            .sheet(isPresented: Binding(get: { panel != nil }, set: { if !$0 { panel = nil } })) { secondary }
            .confirmationDialog("Forget this Mac?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
                Button("Forget Mac", role: .destructive) { if let device = forgetting { store.forget(device) }; forgetting = nil }
            } message: { Text("Listening will stop. You will need to scan its QR code again.") }
            .onAppear { updateForegroundState() }
            .onChange(of: scenePhase) { _, _ in updateForegroundState() }
            .onOpenURL { _ in updateForegroundState() }
            .onReceive(controlNavigation.$playbackRequest) { _ in consumePlaybackRequest() }
            .onReceive(controlNavigation.$resumeRequest) { _ in consumeResumeRequest() }
            .onReceive(controlNavigation.$devicesRequest) { request in
                guard request != nil else { return }
                panel = nil
                if store.showScanner { store.cancelScanner() }
                store.dismissSuggestions()
                scroll.scrollTo("relay.devices", anchor: .top)
                controlNavigation.devicesRequest = nil
            }
          }
        }
    }
    private func updateForegroundState() {
        switch scenePhase {
        case .active: store.setForeground(true); consumeResumeRequest(); consumePlaybackRequest()
        case .background: store.setForeground(false)
        case .inactive: break // Control Center and permission sheets are not backgrounding.
        @unknown default: break
        }
    }
    private func consumePlaybackRequest() {
        guard scenePhase == .active, controlNavigation.playbackRequest != nil else { return }
        store.setForeground(true)
        controlNavigation.playbackRequest = nil
        panel = nil
        if store.sharing == .sharing { store.pauseResume() } else { store.resumePrevious() }
    }
    private func consumeResumeRequest() {
        guard scenePhase == .active, controlNavigation.resumeRequest != nil else { return }
        store.setForeground(true)
        controlNavigation.resumeRequest = nil
        panel = nil
        store.resumePrevious()
    }
    private var availableDevices: [RelayDashboardStore.Device] {
        store.devices.filter { store.available($0) && !isActive($0) }
    }
    private var unidentifiedPeers: [RelayDiscoveredPeer] {
        store.peers.filter { peer in !store.devices.contains { $0.service == peer.name } }
    }
    private func deviceGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }
    private func isActive(_ device: RelayDashboardStore.Device) -> Bool { (store.connected || store.busy) && store.selected?.id == device.id }
    private func row(_ device: RelayDashboardStore.Device, active: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(device.name).font(.headline)
                Text(active ? (store.connected ? "Connected" : "Connecting…") : store.available(device) ? (device.trusted ? "Available" : "Verify connection") : "Not nearby").font(.caption).foregroundStyle(.secondary)
                if store.preferredID == device.id.uuidString { Label("Preferred", systemImage: "pin.fill").font(.caption) }
            }
            Spacer()
            if active { Button(store.connected ? "Disconnect" : "Cancel", action: store.disconnect) }
            else { Button("Connect") { store.connect(device) }.disabled(store.connected || store.busy || !store.available(device)) }
        }.padding(.vertical, 4).contextMenu {
            Button(store.preferredID == device.id.uuidString ? "Unpin Mac" : "Prefer this Mac", systemImage: "pin") { store.prefer(device) }
            Button("Forget Mac", role: .destructive) { forgetting = device }
        }
    }
    private var quickConnect: some View {
        VStack(spacing: 20) {
            Label("Relay", systemImage: "laptopcomputer.and.iphone").font(.headline)
            Text("Your Mac is nearby").font(.title2.bold())
            ForEach(store.suggestions) { device in
                HStack(spacing: 16) {
                    Image(systemName: "laptopcomputer").font(.largeTitle).foregroundStyle(.tint)
                    VStack(alignment: .leading) { Text(device.name).font(.headline); Text(store.available(device) ? "Ready to connect" : "No longer nearby").font(.caption) }
                    Spacer()
                    Button("Connect") { store.connect(device) }.buttonStyle(.borderedProminent).disabled(store.busy || !store.available(device))
                }.frame(minHeight: 64)
            }
            if store.busy { ProgressView("Connecting securely…"); Button("Cancel", action: store.disconnect) }
            if let error = store.connectionError { Text(error).font(.caption).foregroundStyle(.red) }
            if store.eligibleCount > 2 { Button("View All Devices", action: store.dismissSuggestions) }
            Button("Not Now", action: store.dismissSuggestions)
        }.padding(24).presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(store.suggestions.count == 1 ? 340 : 440), .large]).presentationDragIndicator(.visible)
    }
    private var secondary: some View {
        NavigationStack {
            Form {
                if panel == "Developer audio" {
                    Picker("Source", selection: $store.developerSource) {
                        Text("Microphone").tag(0); Text("440 Hz tone").tag(1); Text("Mono fixture").tag(2); Text("Stereo fixture").tag(3); Text("Audio file").tag(4)
                    }.disabled(store.developerRunning || store.developerBusy)
                    if store.developerSource == 4 { Button("Choose audio file") { importing = true }; Text(store.importedURL?.lastPathComponent ?? "No file selected") }
                    Button(store.developerRunning ? "Stop source" : "Start source") { if store.developerRunning { store.stopDeveloper() } else { store.startDeveloper() } }.disabled(!store.canRunDeveloper)
                    Text(store.message)
                } else if panel == "Diagnostics" {
                    Text("Build: \(RelayBuildIdentity.current)").textSelection(.enabled)
                    Text(store.message).textSelection(.enabled)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in Text(store.metricsSummary).font(.caption.monospacedDigit()) }
                    Button("Save metrics report", action: store.saveReport)
                    if let url = store.reportURL { ShareLink("Share report", item: url) }
                } else {
                    Section("Paired Macs") {
                        if store.legacy { Button("Forget legacy pairing", role: .destructive, action: store.forgetLegacyPairing) }
                        ForEach(store.devices) { device in
                            VStack(alignment: .leading) {
                                Text(device.name)
                                Button(store.preferredID == device.id.uuidString ? "Unpin" : "Prefer this Mac") { store.prefer(device) }
                                Button("Forget", role: .destructive) { panel = nil; forgetting = device }
                            }
                        }
                    }
                    Section("Permissions") {
                        Link("Open Relay Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                        Text("Allow Local Network to find Macs and Camera to scan codes. Bluetooth is not required.")
                    }
                    Section {
                        Picker("Playback priority", selection: $playbackPriority) {
                            Text("Video sync").tag(RelayPlaybackPriority.video)
                            Text("Fewer gaps").tag(RelayPlaybackPriority.continuity)
                        }
                    } footer: {
                        Text("Video sync reduces delay. If audio breaks up on Wi-Fi, choose Fewer gaps. Changes apply the next time you start sharing.")
                    }
                    Section {
                        Toggle("Compact Wi-Fi audio", isOn: $compactAudio)
                    } footer: {
                        Text("Uses 16-bit stereo to halve audio traffic with compatible Macs. Turn off for full 32-bit precision. Reconnect to apply.")
                    }
                    Section("Listening") {
                        Text("Start sharing on your Mac. Active listening continues with the screen locked. Idle and paused connections may close when iOS suspends Relay.")
                        if let text = store.activityStatus { Text(text) }
                        if let text = store.sourceStatus { Text(text) }
                    }
                }
            }.navigationTitle(panel ?? "Settings").toolbar { Button("Done") { panel = nil } }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { if case .success(let url) = $0 { store.importedURL = url } }
        }
    }
}
struct RelayGlassControl: ViewModifier {
    let reduceTransparency: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency { content.buttonStyle(.glass).buttonBorderShape(.circle) }
        else { content.buttonStyle(.bordered).background(Color(uiColor: .secondarySystemBackground), in: Circle()) }
    }
}
