import SwiftUI
import UniformTypeIdentifiers
import Combine
import AVFoundation
import RelayCore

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
        case .bundledStereoFixture: "Bundled stereo fixture (format check)"
        case .audioFile: "Audio file"
        }
    }
}

struct ContentView: View {
    private let metricsTicker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @State private var transport = RelayTransport()
    @State private var audioEngine = RelayAudioEngine()
    @State private var sourceSelection: AudioSourceSelection = .microphone
    @State private var selectedAudioURL: URL?
    @State private var isImportingAudio = false
    @State private var isStreaming = false
    @State private var status = "Connecting to Mac…"
    @State private var selectedFormat = "No source selected"
    @State private var metricsSummary = "Waiting for connection metrics"

    var body: some View {
        VStack(spacing: 16) {
            Text("Relay")
                .font(.largeTitle)
                .bold()

            Text("Repeatable Audio Test")

            Text(selectedFormat)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Audio Source", selection: $sourceSelection) {
                ForEach(AudioSourceSelection.allCases) { source in
                    Text(source.title).tag(source)
                }
            }

            if sourceSelection == .audioFile {
                Button("Choose Audio File") {
                    isImportingAudio = true
                }

                Text(selectedAudioURL?.lastPathComponent ?? "No file selected")
                    .font(.caption)
                    .lineLimit(1)
            }

            Button(isStreaming ? "Stop Source" : "Start Source") {
                if isStreaming {
                    audioEngine.stop()
                    isStreaming = false
                    status = "Audio source stopped"
                } else {
                    startSelectedSource()
                }
            }
            .disabled(sourceSelection == .audioFile && selectedAudioURL == nil)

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
            transport.connect(to: "192.168.1.8")
        }
        .onReceive(metricsTicker) { _ in
            let snapshot = transport.currentMetricsSnapshot()
            let counters = snapshot.counters
            metricsSummary = "\(counters.sentAudioPackets) audio packets · "
                + "\(counters.sentAudioPayloadBytes) payload bytes · "
                + String(format: "%.1f KB/s", snapshot.sentFramedBytesPerSecond / 1_000)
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

        do {
            try audioEngine.start(
                source: source,
                onPrepared: { format, sourceContext in
                    var context = sourceContext
                    context["audioSampleRateHz"] = String(format.sampleRate)
                    context["audioChannels"] = String(format.channelCount)
                    context["audioSampleFormat"] = String(describing: format.commonFormat)
                    transport.setMetricsContext(context)
                    selectedFormat = "\(Int(format.sampleRate)) Hz · \(format.channelCount) ch · \(format.commonFormat)"
                    status = "Streaming \(source.displayName) at \(Int(format.sampleRate)) Hz"
                    isStreaming = true
                },
                onAudioPacket: { packet in
                    transport.send(packet)
                },
                onCompletion: { result in
                    DispatchQueue.main.async {
                        isStreaming = false
                        audioEngine.stop()
                        switch result {
                        case .success:
                            status = "Audio source completed"
                        case .failure(let error):
                            status = "Audio source failed: \(error.localizedDescription)"
                        }
                    }
                }
            )
        } catch {
            isStreaming = false
            status = error.localizedDescription
        }
    }
}
