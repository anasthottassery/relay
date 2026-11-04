//
//  ContentView.swift
//  Relay
//
//  Created by Anas on 11/08/26.
//

import SwiftUI

struct ContentView: View {

    private let transport: RelayTransport

    init() {
        self.transport = RelayTransport(audioPlayer: RelayAudioPlayer())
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
            transport.startServer()
        }
    }
}
