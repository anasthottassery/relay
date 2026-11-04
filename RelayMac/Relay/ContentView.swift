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

    init() {
        self.transport = RelayTransport(audioPlayer: RelayAudioPlayer())
    }

    var body: some View {

        VStack(spacing: 16) {

            Text("Relay")
                .font(.largeTitle)
                .bold()

            Text("macOS Host")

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
            transport.startServer()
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
