import SwiftUI

@main struct RelayApp: App {
    @NSApplicationDelegateAdaptor(RelayAppDelegate.self) private var delegate
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.showWindow(panel: "Settings") }.keyboardShortcut(",")
                }
                CommandGroup(after: .appSettings) {
                    Button("Pair iPhone…") { delegate.showWindow(panel: "Pair an iPhone") }
                    #if DEBUG
                    Button("Diagnostics…") { delegate.showWindow(panel: "Diagnostics") }
                    #endif
                }
                CommandGroup(replacing: .windowSize) { }
                CommandGroup(replacing: .appTermination) {
                    Button("Quit Relay", action: delegate.model.quit).keyboardShortcut("q")
                }
            }
    }
}
