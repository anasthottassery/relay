//
//  ContentView.swift
//  Relay
//
//  Created by Anas on 11/08/26.
//

import SwiftUI

struct ContentView: View {

    private let audioPlayer: RelayAudioPlayer
    private let transport: RelayTransport

    init() {
        let player = RelayAudioPlayer()

        self.audioPlayer = player
        self.transport = RelayTransport(
            audioPlayer: player
        )
    }

    var body: some View {

        VStack(spacing: 16) {

            Text("Relay")
                .font(.largeTitle)
                .bold()

            Text("macOS Host")

            Button("Save Metrics Report") {
                guard transport.exportMetricsReport() != nil else {
                    print("Connect Relay peers before saving a metrics report")
                    return
                }
            }

        }
        .padding()
        .onAppear {

            do {
                try audioPlayer.start()
                transport.startServer()
            } catch {
                print("Startup error:", error)
            }
        }
    }
}
