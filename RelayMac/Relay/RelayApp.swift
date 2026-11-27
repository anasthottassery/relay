import SwiftUI

@main struct RelayApp: App {
    @NSApplicationDelegateAdaptor(RelayAppDelegate.self) private var delegate
    @StateObject private var model = RelayMacModel()
    var body: some Scene {
        MenuBarExtra {
            RelayMenuBar(model: model).task { model.start() }
        } label: {
            RelayMenuBarIcon(model: model).task { model.start() }
        }.menuBarExtraStyle(.window)
        Window("Relay", id: "relay") {
            ContentView(model: model).task { model.start() }
        }
        .defaultSize(width: 480, height: 520)
        .defaultLaunchBehavior(.suppressed)
        .commands {
            CommandGroup(replacing: .appTermination) { Button("Quit Relay", action: model.quit).keyboardShortcut("q") }
        }
    }
}
