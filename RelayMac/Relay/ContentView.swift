//
//  ContentView.swift
//  Relay
//
//  Created by Anas on 11/08/26.
//

import SwiftUI
import RelayCore

struct ContentView: View {

    private let transport: RelayTransport
    @State private var initialTargetPackets = 4
    @State private var adaptationEnabled = true
    @State private var macToneChannels: UInt16 = 1
    @State private var isMacToneNegotiating = false
    @State private var isMacToneActive = false
    @State private var macToneStatus = "Mac → iPhone test fixture is stopped"
    @State private var incomingAudioStatus = "iPhone → Mac audio is stopped"
    @State private var serverStatus = "Starting Relay listener…"
    @State private var peerStatus = "No iPhone connected"
    @State private var isPeerConnected = false
    @State private var pairingCode = "Generating secure pairing code…"

    init() {
        self.transport = RelayTransport(audioPlayer: RelayAudioPlayer())
    }

    var body: some View {

        VStack(spacing: 16) {

            Text("Relay")
                .font(.largeTitle)
                .bold()

            Text("macOS Host")

            Text("Pairing code · enter this on your trusted iPhone")
                .font(.caption)
                .multilineTextAlignment(.center)

            Text(pairingCode)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .multilineTextAlignment(.center)

            Button("Rotate Pairing Code") {
                transport.rotatePairingCode()
            }

            Text(serverStatus)
                .font(.caption)
                .multilineTextAlignment(.center)

            Text(peerStatus)
                .font(.footnote)
                .multilineTextAlignment(.center)

            Button("Disconnect iPhone") {
                transport.disconnectPeer()
            }
            .disabled(!isPeerConnected)

            Picker("Mac bundled fixture", selection: $macToneChannels) {
                Text("Mono").tag(UInt16(1))
                Text("Stereo L/R").tag(UInt16(2))
            }
            .pickerStyle(.segmented)
            .disabled(isMacToneActive || isMacToneNegotiating)

            Button(isMacToneActive ? "Stop Mac → iPhone" : "Send Test Fixture → iPhone") {
                if isMacToneActive {
                    transport.stopMacTestFixture()
                    isMacToneActive = false
                    macToneStatus = "Mac → iPhone test fixture stopped"
                } else {
                    startMacTestFixture()
                }
            }
            .disabled(isMacToneNegotiating)

            Text(macToneStatus)
                .font(.caption)
                .multilineTextAlignment(.center)

            Text(incomingAudioStatus)
                .font(.caption)
                .multilineTextAlignment(.center)

            Picker("Initial buffer target", selection: $initialTargetPackets) {
                ForEach([2, 4, 6], id: \.self) { packetCount in
                    Text("\(packetCount * 10) ms").tag(packetCount)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Adapt target after delay or underrun", isOn: $adaptationEnabled)

            Button("Apply to Next Stream") {
                applyBufferConfiguration()
            }

            Text("Current stream keeps its selected settings. Maximum queue: 120 ms.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Save Metrics Report") {
                guard transport.exportMetricsReport() != nil else {
                    print("Connect Relay peers before saving a metrics report")
                    return
                }
            }

        }
        .padding()
        .onAppear {
            applyBufferConfiguration()
            transport.onServerStatus = { message in
                DispatchQueue.main.async {
                    serverStatus = message
                }
            }
            transport.onConnectionStatus = { message in
                DispatchQueue.main.async {
                    peerStatus = message
                    isPeerConnected = message.hasPrefix("iPhone connected")
                        || message.hasPrefix("Connected to")
                }
            }
            transport.onPairingCode = { code in
                DispatchQueue.main.async {
                    pairingCode = code ?? "Could not create a pairing code"
                }
            }
            transport.onIncomingAudioStreamState = { isActive, format in
                DispatchQueue.main.async {
                    if isActive, let format {
                        incomingAudioStatus = "iPhone → Mac: \(format.description)"
                    } else {
                        incomingAudioStatus = "iPhone → Mac audio is stopped"
                    }
                }
            }
            transport.onMacOutgoingAudioStreamState = { isActive, format in
                DispatchQueue.main.async {
                    isMacToneActive = isActive
                    if isActive, let format {
                        macToneStatus = "Mac → iPhone: \(format.description)"
                    } else if !isMacToneNegotiating {
                        macToneStatus = "Mac → iPhone test fixture is stopped"
                    }
                }
            }
            transport.startServer()
        }
    }

    private func startMacTestFixture() {
        let format = RelayAudioFormat(
            sampleRateHz: 48_000,
            channelCount: macToneChannels,
            channelLayout: macToneChannels == 1 ? .mono : .stereoLeftRight,
            framesPerPacket: 480
        )
        isMacToneNegotiating = true
        macToneStatus = "Negotiating Mac → iPhone test fixture…"
        transport.startMacTestFixture(format: format) { result in
            DispatchQueue.main.async {
                isMacToneNegotiating = false
                switch result {
                case .success(let negotiatedFormat):
                    isMacToneActive = true
                    macToneStatus = "Mac → iPhone: \(negotiatedFormat.description)"
                case .failure(let error):
                    isMacToneActive = false
                    macToneStatus = error.localizedDescription
                }
            }
        }
    }

    private func applyBufferConfiguration() {
        transport.setPlaybackBufferConfiguration(
            RelayPlaybackBufferConfiguration(
                minimumTargetPackets: 2,
                initialTargetPackets: initialTargetPackets,
                maximumTargetPackets: 12,
                stableIntervalsBeforeDecrease: 200,
                adaptationEnabled: adaptationEnabled
            )
        )
    }
}
