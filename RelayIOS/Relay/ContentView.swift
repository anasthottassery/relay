import SwiftUI
import UniformTypeIdentifiers
import Combine
import AVFoundation
import RelayCore
import RelaySecurity
import Network
import VisionKit

private enum AudioSourceSelection: String, CaseIterable, Identifiable {
    case microphone
    case generatedTone
    case bundledMonoFixture
    case bundledStereoFixture
    case audioFile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .generatedTone: "Generated 440 Hz tone"
        case .bundledMonoFixture: "Bundled mono fixture (5 s)"
        case .bundledStereoFixture: "Bundled stereo fixture (5 s)"
        case .audioFile: "Audio file"
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    private let metricsTicker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @State private var transport = RelayTransport.shared
    @State private var peerBrowser = RelayPeerBrowser()
    @State private var audioEngine = RelayAudioEngine()
    @State private var discoveredPeers: [RelayDiscoveredPeer] = []
    @State private var discoveryStatus = "Discovery is stopped"
    @State private var connectionStatus = "Disconnected"
    @State private var isBrowsing = false
    @State private var connectionPhase: RelayConnectionPhase = .disconnected
    @State private var pendingPeer: RelayPeerBookmark?
    @AppStorage("relay.lastAuthenticatedMac.v1") private var savedMacData = Data()
    @State private var confirmForget = false
    @State private var showScanner = false
    @State private var scannerMessage = "Point the camera at the QR code in Relay on your Mac."
    @State private var requestingCamera = false
    @State private var pairingCodeInput = ""
    @State private var isPaired = false
    @State private var pairingStatus = "Pairing is not configured"
    @State private var sourceSelection: AudioSourceSelection = .microphone
    @State private var selectedAudioURL: URL?
    @State private var isImportingAudio = false
    @State private var isStreaming = false
    @State private var isNegotiating = false
    @State private var macAudioStatus = "Mac → iPhone audio is stopped"
    @State private var peerAudioFormats: [RelayAudioFormat]?
    @State private var status = "Choose a nearby RelayMac"
    @State private var selectedFormat = "No source selected"
    @State private var metricsSummary = "Waiting for connection metrics"
    @State private var isReceiving = false
    @State private var listeningState = RelayListeningState()
    @State private var listeningError: String?
    @State private var sourcePlaybackStatus: String?
    @State private var liveActivityStatus: String?
    @State private var reportURL: URL?
    @State private var configured = false
    private var isConnecting: Bool { connectionPhase.isBusy }
    private var savedMac: RelayPeerBookmark? {
        guard let peer = try? JSONDecoder().decode(RelayPeerBookmark.self, from: savedMacData), peer.isValid else { return nil }
        return peer
    }

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 20) {
            Text("Relay")
                .font(.largeTitle)
                .bold()

            Label("Listen to your Mac", systemImage: "hifispeaker.fill").font(.title2.bold())
            Text("Connect on the same Wi-Fi, then choose Share Mac Audio on your Mac.").foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label(listeningTitle,
                          systemImage: listeningState.phase == .paused ? "pause.circle.fill" : isReceiving ? "waveform" : "iphone").font(.headline)
                    Text(listeningDetail)
                        .font(.subheadline).foregroundStyle(.secondary)
                    if isReceiving, listeningState.phase != .stopped {
                        Button {
                            if listeningState.phase == .playing { transport.pauseListening() }
                            else { transport.resumeListening() }
                        } label: {
                            Label(listeningState.phase == .playing ? "Pause" : "Resume",
                                  systemImage: listeningState.phase == .playing ? "pause.fill" : "play.fill")
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(listeningState.phase == .paused && !listeningState.canResume)
                        .accessibilityIdentifier("relay.listening.pauseResume")
                        if let sourcePlaybackStatus {
                            Text(sourcePlaybackStatus).font(.caption).foregroundStyle(.secondary)
                        }
                        if let liveActivityStatus {
                            Text(liveActivityStatus).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }

            connectionCard

            DisclosureGroup("Developer audio sources") {
            Text(selectedFormat)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(macAudioStatus)
                .font(.caption)

            Picker("Audio Source", selection: $sourceSelection) {
                ForEach(AudioSourceSelection.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .disabled(isStreaming || isNegotiating)

            if sourceSelection == .audioFile {
                Button("Choose Audio File") {
                    isImportingAudio = true
                }
                .disabled(isStreaming || isNegotiating)

                Text(selectedAudioURL?.lastPathComponent ?? "No file selected")
                    .font(.caption)
                    .lineLimit(1)
            }

            Button(isStreaming ? "Stop Source" : "Start Source") {
                if isStreaming {
                    audioEngine.stop()
                    transport.endAudioStream()
                    isStreaming = false
                    status = "Audio source stopped"
                } else {
                    startSelectedSource()
                }
            }
            .disabled(
                isNegotiating
                    || (!isStreaming && peerAudioFormats == nil)
                    || (!isStreaming && sourceSelection == .audioFile && selectedAudioURL == nil)
            )

            }
            DisclosureGroup("Diagnostics") {
            Text("Test build: \(RelayBuildIdentity.current)").font(.caption).textSelection(.enabled)
            Button("Save Metrics Report") {
                guard let url = transport.exportMetricsReport() else {
                    status = "Connect to a Mac before saving a metrics report"
                    return
                }
                reportURL = url
                status = "Metrics report ready to share"
            }
            if let reportURL { ShareLink("Share Metrics Report", item: reportURL) }

            Text(status)
                .font(.footnote)
                .multilineTextAlignment(.center)

            Text(metricsSummary)
                .font(.caption.monospacedDigit())
                .multilineTextAlignment(.center)
            }
        }
        .padding()
        }
        .confirmationDialog("Forget this Mac?", isPresented: $confirmForget) {
            Button("Forget Pairing", role: .destructive) { forgetPairing() }
        } message: {
            Text("Listening will stop. You will need to scan or paste the Mac’s pairing code to connect again.")
        }
        .sheet(isPresented: $showScanner) {
            NavigationStack {
                RelayPairingScanner(onCode: { value in
                    guard showScanner, !isPaired else { return }
                    guard RelayPairingSecretStore.parsePairingInput(value) != nil else {
                        scannerMessage = "This is not a supported Relay pairing code. Scan the code shown inside RelayMac."
                        return
                    }
                    pairingCodeInput = value
                    savePairingCode()
                    showScanner = false
                }, onError: { message in
                    pairingStatus = message
                    showScanner = false
                })
                .safeAreaInset(edge: .bottom) { Text(scannerMessage).padding().frame(maxWidth: .infinity).background(.regularMaterial) }
                .navigationTitle("Scan Mac QR Code")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showScanner = false } } }
            }
        }
        .fileImporter(
            isPresented: $isImportingAudio,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                selectedAudioURL = urls.first
                status = selectedAudioURL.map { "Selected \($0.lastPathComponent)" } ?? "No file selected"
            case .failure(let error):
                status = "Audio file selection failed: \(error.localizedDescription)"
            }
        }
        .onAppear {
            guard !configured else {
                updateDiscovery()
                return
            }
            configured = true
            do {
                isPaired = try RelayPairingSecretStore.load(for: .iosPeer) != nil
                pairingStatus = isPaired
                    ? "This iPhone has a secure Relay pairing"
                    : "Scan the QR code or paste the pairing code shown on your Mac."
            } catch {
                pairingStatus = "Could not read pairing from Keychain: \(error.localizedDescription)"
            }
            peerBrowser.onState = { message, isActive in
                discoveryStatus = message
                isBrowsing = isActive
            }
            peerBrowser.onPeers = { peers in
                discoveredPeers = peers
            }
            transport.onConnectionStatus = { message in
                connectionStatus = message
            }
            transport.onConnectionPhase = { phase in
                connectionPhase = phase
                if phase == .connected, let pendingPeer, pendingPeer.isValid,
                   let data = try? JSONEncoder().encode(pendingPeer) { savedMacData = data }
                if !phase.isBusy { pendingPeer = nil }
                updateDiscovery()
            }
            connectionPhase = transport.connectionPhase
            transport.onMacAudioStreamState = { isActive, format in
                DispatchQueue.main.async {
                    isReceiving = isActive
                    if isActive, let format {
                        macAudioStatus = "Mac → iPhone: \(format.description)"
                    } else {
                        macAudioStatus = "Mac → iPhone audio is stopped"
                    }
                }
            }
            transport.onListeningState = { state, error in
                listeningState = state
                listeningError = error
                if state.phase == .stopped { sourcePlaybackStatus = nil }
            }
            transport.onSourcePlaybackStatus = { sourcePlaybackStatus = $0 }
            transport.onLiveActivityStatus = { liveActivityStatus = $0 }
            listeningState = transport.listeningState
            isReceiving = transport.isReceivingMacAudio
            transport.onPeerAudioFormats = { formats in
                peerAudioFormats = formats
                updateDiscovery()
                guard let formats else {
                    if isStreaming {
                        audioEngine.stop()
                        isStreaming = false
                    }
                    status = "Disconnected from Mac"
                    return
                }
                status = formats.isEmpty
                    ? "Connected, but Mac advertised no supported audio formats"
                    : "Connected · choose Share Mac Audio on your Mac"
            }
            updateDiscovery()
        }
        .onDisappear {
            peerBrowser.stopBrowsing()
        }
        .onChange(of: scenePhase) { _, phase in
            updateDiscovery()
            if phase == .background { showScanner = false }
            if phase == .active { transport.applicationBecameActive() }
        }
        .onOpenURL { url in
            if url.scheme == "relay", url.host == "listening" { transport.applicationBecameActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            audioEngine.stop()
            transport.endAudioStream()
            isStreaming = false
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            audioEngine.stop()
            transport.endAudioStream()
            isStreaming = false
        }
        .onReceive(metricsTicker) { _ in
            let snapshot = transport.currentMetricsSnapshot()
            let counters = snapshot.counters
            metricsSummary = "\(counters.sentAudioPackets) audio packets · "
                + "\(counters.receivedAudioPackets) received · "
                + "\(counters.playbackBuffer?.underruns ?? 0) playback underruns · "
                + String(format: "%.1f KB/s sent", snapshot.sentFramedBytesPerSecond / 1_000)
        }
    }

    private var listeningTitle: String {
        if listeningState.phase == .paused { return "Listening paused" }
        return isReceiving ? "Listening to your Mac" : peerAudioFormats != nil ? "Ready to listen" : "Waiting for your Mac"
    }

    private var listeningDetail: String {
        if let listeningError { return listeningError }
        switch listeningState.reason {
        case .interruption: return "Paused for a call or other audio. Your Mac stays connected."
        case .otherAudio: return "Tap Resume when you’re ready to listen again."
        case .routeChanged: return "Audio device disconnected. Check your output, then tap Resume."
        case .audioUnavailable: return "Audio is unavailable. Tap Resume when your audio device is ready."
        case .user: return "Tap Resume to return to your Mac’s live audio."
        case nil: return isReceiving ? "Use your iPhone volume buttons to adjust listening volume." : "Audio starts here when your Mac begins sharing."
        }
    }

    private func startSelectedSource() {
        let source: RelayAudioSource
        switch sourceSelection {
        case .microphone:
            source = MicrophoneAudioSource()
        case .generatedTone:
            source = GeneratedToneAudioSource()
        case .bundledMonoFixture:
            let fixtureName = "relay-mono-440hz-48khz-5s"
            guard let url = Bundle.main.url(
                forResource: fixtureName,
                withExtension: "wav",
                subdirectory: "AudioFixtures"
            ) ?? Bundle.main.url(forResource: fixtureName, withExtension: "wav") else {
                status = "Bundled mono fixture is missing from the app"
                return
            }
            source = PCMFileAudioSource(
                url: url,
                sourceID: "bundledMonoFixture",
                displayName: "Bundled mono fixture"
            )
        case .bundledStereoFixture:
            let fixtureName = "relay-stereo-left-440hz-right-880hz-48khz-5s"
            guard let url = Bundle.main.url(
                forResource: fixtureName,
                withExtension: "wav",
                subdirectory: "AudioFixtures"
            ) ?? Bundle.main.url(forResource: fixtureName, withExtension: "wav") else {
                status = "Bundled stereo fixture is missing from the app"
                return
            }
            source = PCMFileAudioSource(
                url: url,
                sourceID: "bundledStereoFixture",
                displayName: "Bundled stereo fixture"
            )
        case .audioFile:
            guard let selectedAudioURL else { return }
            source = PCMFileAudioSource(url: selectedAudioURL)
        }

        guard let peerAudioFormats else {
            status = "Connect to RelayMac before starting an audio source"
            return
        }

        let preparedSource: RelayPreparedAudioSource
        do {
            preparedSource = try audioEngine.prepare(source: source)
        } catch {
            status = error.localizedDescription
            return
        }

        guard let proposedFormat = RelayAudioFormatNegotiator.select(
            sourceSampleRateHz: preparedSource.sourceFormat.sampleRate,
            sourceChannelCount: UInt16(preparedSource.sourceFormat.channelCount),
            peerCapabilities: peerAudioFormats
        ) else {
            audioEngine.cancelPreparation(preparedSource)
            status = RelayAudioSourceError.noCompatiblePeerFormat.localizedDescription
            return
        }

        isNegotiating = true
        status = "Negotiating \(proposedFormat.description) with Mac…"
        transport.negotiateAudioFormat(proposedFormat) { result in
            DispatchQueue.main.async {
                isNegotiating = false
                switch result {
                case .failure(let error):
                    audioEngine.cancelPreparation(preparedSource)
                    status = error.localizedDescription

                case .success(let acceptedFormat):
                    var context = preparedSource.metricsContext
                    context["sourceSampleRateHz"] = String(preparedSource.sourceFormat.sampleRate)
                    context["sourceChannels"] = String(preparedSource.sourceFormat.channelCount)
                    context["sourceSampleFormat"] = String(describing: preparedSource.sourceFormat.commonFormat)
                    context["wireAudioFormat"] = acceptedFormat.identifier
                    context["audioSampleRateHz"] = String(acceptedFormat.sampleRateHz)
                    context["audioChannels"] = String(acceptedFormat.channelCount)
                    context["audioSampleFormat"] = "Float32 little-endian interleaved"
                    transport.setMetricsContext(context)

                    do {
                        try audioEngine.start(
                            preparedSource: preparedSource,
                            using: acceptedFormat,
                            onPrepared: { sourceFormat, wireFormat, _ in
                                selectedFormat = "Source \(Int(sourceFormat.sampleRate)) Hz / \(sourceFormat.channelCount) ch → Relay \(wireFormat.description)"
                                status = "Streaming \(preparedSource.displayName)"
                                isStreaming = true
                            },
                            onAudioPacket: { packet in
                                transport.send(packet)
                            },
                            onCompletion: { completion in
                                isStreaming = false
                                transport.endAudioStream()
                                audioEngine.stop()
                                switch completion {
                                case .success:
                                    status = "Audio source completed"
                                case .failure(let error):
                                    status = "Audio source failed: \(error.localizedDescription)"
                                }
                            }
                        )
                    } catch {
                        transport.endAudioStream()
                        audioEngine.cancelPreparation(preparedSource)
                        isStreaming = false
                        status = error.localizedDescription
                    }
                }
            }
        }
    }

    private var connectionCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                Label(isPaired ? "Your Mac" : "Pair your Mac", systemImage: isPaired ? "desktopcomputer" : "qrcode")
                    .font(.headline)
                Text(pairingStatus).font(.callout).foregroundStyle(.secondary)
                if !isPaired {
                    Button(action: beginScanning) {
                        Label("Scan Mac QR Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).disabled(requestingCamera)
                        .accessibilityIdentifier("relay.pair.scan")
                    Text("On your Mac, open Relay → Pair an iPhone.").font(.caption)
                    DisclosureGroup("Paste or type a code instead") {
                        VStack(alignment: .leading, spacing: 10) {
                            SecureField("Pairing code from your Mac", text: $pairingCodeInput)
                                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder).accessibilityIdentifier("relay.pair.code")
                            PasteButton(payloadType: String.self) { values in
                                if let value = values.first { pairingCodeInput = String(value.prefix(256)) }
                            }
                            Button("Save Pairing Code", action: savePairingCode)
                                .disabled(pairingCodeInput.isEmpty).accessibilityIdentifier("relay.pair.save")
                        }.padding(.top, 8)
                    }
                    Button("Open Relay Permissions") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }.font(.caption)
                }
                if isConnecting {
                    ProgressView(connectionPhase == .validating ? "Checking Relay compatibility…" : "Connecting securely…")
                    Button("Cancel Connection") { transport.disconnect() }
                        .accessibilityIdentifier("relay.connection.cancel")
                } else if connectionPhase == .connected {
                    Text(connectionStatus).font(.callout)
                    Button("Disconnect from Mac") {
                        audioEngine.stop()
                        transport.endAudioStream()
                        transport.disconnect()
                        isStreaming = false
                    }
                } else {
                    Text(connectionStatus).font(.callout).accessibilityIdentifier("relay.connection.status")
                    if isPaired, let savedMac {
                        Button("Reconnect to \(savedMac.name)") {
                            connect(to: .service(name: savedMac.name, type: RelayPeerBrowser.serviceType,
                                                 domain: savedMac.domain, interface: nil))
                        }.buttonStyle(.borderedProminent).accessibilityIdentifier("relay.connection.reconnect")
                    }
                    Text("Nearby Macs").font(.subheadline.bold())
                    if discoveredPeers.isEmpty {
                        Text("Keep Relay open on your Mac and both devices on the same local network. If nothing appears, check Local Network access in Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(discoveredPeers) { peer in
                        Button { connect(to: peer.endpoint) } label: {
                            Label(peer.name, systemImage: "desktopcomputer").frame(maxWidth: .infinity, alignment: .leading)
                        }.disabled(!isPaired)
                    }
                    Text(discoveryStatus).font(.caption).foregroundStyle(.secondary)
                    Button("Refresh Nearby Macs") { peerBrowser.stopBrowsing(); updateDiscovery() }
                    if isPaired {
                        Text("If pairing was reset on the Mac, forget this pairing and scan its new code.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if isPaired {
                    Button("Forget Pairing…", role: .destructive) { confirmForget = true }
                        .accessibilityIdentifier("relay.pair.forget")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
    }

    private func connect(to endpoint: NWEndpoint) {
        guard isPaired, connectionPhase.canConnect else { return }
        if case let .service(name, _, domain, _) = endpoint {
            pendingPeer = RelayPeerBookmark(name: name, domain: domain)
        }
        transport.connect(to: endpoint)
    }

    private func beginScanning() {
        guard DataScannerViewController.isSupported else {
            pairingStatus = "QR scanning is not supported on this device. Paste the pairing code instead."
            return
        }
        requestingCamera = true
        Task { @MainActor in
            defer { requestingCamera = false }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard allowed, DataScannerViewController.isAvailable else {
                pairingStatus = "Camera access is unavailable. Allow Camera in Relay Settings, or paste the pairing code."
                return
            }
            guard scenePhase == .active, !isPaired else { return }
            scannerMessage = "Point the camera at the QR code in Relay on your Mac."
            showScanner = true
        }
    }

    private func forgetPairing() {
        do {
            try RelayPairingSecretStore.delete(for: .iosPeer)
            audioEngine.stop()
            transport.disconnect()
            isStreaming = false
            savedMacData = Data()
            pendingPeer = nil
            isPaired = false
            pairingCodeInput = ""
            pairingStatus = "Pairing removed. Scan the QR code on your Mac to pair again."
        } catch {
            pairingStatus = "Could not remove pairing: \(error.localizedDescription)"
        }
    }

    private func updateDiscovery() {
        if scenePhase == .active && connectionPhase == .disconnected {
            peerBrowser.startBrowsing()
        } else {
            peerBrowser.stopBrowsing()
        }
    }

    private func savePairingCode() {
        guard let secret = RelayPairingSecretStore.parsePairingInput(pairingCodeInput) else {
            pairingStatus = "That code is incomplete or invalid. Scan the Mac QR code or paste the complete pairing code."
            return
        }
        do {
            try RelayPairingSecretStore.store(secret, for: .iosPeer)
            isPaired = true
            savedMacData = Data()
            pairingCodeInput = ""
            pairingStatus = "Pairing saved. Choose your Mac below to connect."
        } catch {
            pairingStatus = "Could not save pairing in Keychain: \(error.localizedDescription)"
        }
    }
}
