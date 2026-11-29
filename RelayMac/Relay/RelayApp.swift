import SwiftUI

@main struct RelayApp: App {
    @NSApplicationDelegateAdaptor(RelayAppDelegate.self) private var delegate
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.showWindow(panel: "Settings") }.keyboardShortcut(",")
                }
                CommandMenu("Pair iPhone") {
                    Button("Show Pairing Code…") { delegate.showWindow(panel: "Pair an iPhone") }
                }
                CommandMenu("Settings") {
                    Button("Open Relay Settings…") { delegate.showWindow(panel: "Settings") }
                }
                #if DEBUG
                CommandMenu("Diagnostics") {
                    Button("Open Diagnostics…") { delegate.showWindow(panel: "Diagnostics") }
                }
                #endif
                CommandGroup(replacing: .windowSize) { }
                CommandGroup(replacing: .appTermination) {
                    Button("Quit Relay", action: delegate.model.quit).keyboardShortcut("q")
                }
            }
    }
}
