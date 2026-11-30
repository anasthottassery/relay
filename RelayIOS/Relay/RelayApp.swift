//
//  RelayApp.swift
//  Relay
//
//  Created by Anas on 11/08/26.
//

import SwiftUI

@main
struct RelayApp: App {
    init() {
        _ = RelayTransport.shared
        RelayPlaybackControlActions.apply = { streamID, playing in
            try RelayTransport.shared.applyControlPlayback(streamID: streamID, playing: playing)
        }
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
