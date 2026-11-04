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
    private let metricsTicker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @State private var transport = RelayTransport()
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

    var body: some View {
        VStack(spacing: 16) {
            Text("Relay")
                .font(.largeTitle)
                .bold()

            Text("Repeatable Audio Test")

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

            Button("Save Metrics Report") {
                guard transport.exportMetricsReport() != nil else {
                    status = "Connect to a Mac before saving a metrics report"
                    return
                }
                status = "Metrics report saved; see the app log for its path"
            }

            Text(status)
                .font(.footnote)
                .multilineTextAlignment(.center)

            Text(metricsSummary)
                .font(.caption.monospacedDigit())
                .multilineTextAlignment(.center)
        }
        .padding()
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
                    if isActive, let format {
                        macAudioStatus = "Mac → iPhone: \(format.description)"
                    } else {
                        macAudioStatus = "Mac → iPhone audio is stopped"
                    }
                }
            }
            transport.onPeerAudioFormats = { formats in
                peerAudioFormats = formats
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
                    : "Connected to Mac · choose a source to negotiate its format"
            }
            peerBrowser.startBrowsing()
        }
        .onDisappear {
            peerBrowser.stopBrowsing()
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
