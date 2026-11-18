//
//  RelayApp.swift
//  Relay
//
//  Created by Anas on 11/08/26.
//

import SwiftUI

@main
struct RelayApp: App {
    init() { _ = RelayTransport.shared }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
