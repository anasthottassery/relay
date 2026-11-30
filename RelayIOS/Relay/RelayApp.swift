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
        RelayConnectionActions.disconnect = { sessionID in
            try RelayTransport.shared.disconnect(sessionID: sessionID)
        }
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
