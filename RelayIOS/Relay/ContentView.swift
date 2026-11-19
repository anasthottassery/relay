import SwiftUI
import UniformTypeIdentifiers
import Combine
import AVFoundation
import RelayCore
import RelaySecurity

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
    @State private var isConnecting = false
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

            Text(pairingStatus)
                .font(.caption)
                .multilineTextAlignment(.center)

            if isPaired {
                Button("Forget RelayMac Pairing") {
                    transport.disconnect()
                    do {
                        try RelayPairingSecretStore.delete(for: .iosPeer)
                        isPaired = false
                        pairingStatus = "Pairing removed · enter the current code from RelayMac"
                    } catch {
                        pairingStatus = "Could not remove the pairing: \(error.localizedDescription)"
                    }
                }
                .disabled(isConnecting || peerAudioFormats != nil)
            } else {
                SecureField("Pairing code from RelayMac", text: $pairingCodeInput)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                Button("Save Pairing Code") {
                    savePairingCode()
                }
                .disabled(pairingCodeInput.isEmpty)
            }

            HStack {
                Button(isBrowsing ? "Stop Discovery" : "Find Relay Mac") {
                    if isBrowsing {
                        peerBrowser.stopBrowsing()
                    } else {
                        peerBrowser.startBrowsing()
                    }
                }
                .disabled(isConnecting || peerAudioFormats != nil)
            }

            Text(discoveryStatus)
                .font(.caption)
                .multilineTextAlignment(.center)

            Text(connectionStatus)
                .font(.footnote)
                .multilineTextAlignment(.center)

            if discoveredPeers.isEmpty {
                Text("No Relay Macs found yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(discoveredPeers) { peer in
                    Button("Connect to \(peer.name)") {
                        transport.connect(to: peer.endpoint)
                    }
                    .disabled(!isPaired || isConnecting || peerAudioFormats != nil)
                }
            }

            if peerAudioFormats != nil {
                Button("Disconnect from Mac") {
                    audioEngine.stop()
                    transport.endAudioStream()
                    transport.disconnect()
                    isStreaming = false
                    status = "Disconnected from Mac"
                }
            }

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
                    : "Enter the current pairing code shown on RelayMac"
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
                isConnecting = message.hasPrefix("Connecting")
                    || message.hasPrefix("Transport connected")
                    || message.hasPrefix("Waiting for network")
            }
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

    private func updateDiscovery() {
        if scenePhase == .active && peerAudioFormats == nil {
            peerBrowser.startBrowsing()
        } else {
            peerBrowser.stopBrowsing()
        }
    }

    private func savePairingCode() {
        guard let secret = RelayPairingSecretStore.parsePairingCode(pairingCodeInput) else {
            pairingStatus = "Enter all 64 hexadecimal characters from RelayMac"
            return
        }
        do {
            try RelayPairingSecretStore.store(secret, for: .iosPeer)
            isPaired = true
            pairingCodeInput = ""
            pairingStatus = "Secure pairing code stored in this iPhone's Keychain"
        } catch {
            pairingStatus = "Could not save pairing in Keychain: \(error.localizedDescription)"
        }
    }
}
