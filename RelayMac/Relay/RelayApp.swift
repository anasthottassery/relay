import SwiftUI

@main struct RelayApp: App {
    @NSApplicationDelegateAdaptor(RelayAppDelegate.self) private var delegate
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.showWindow(panel: "Settings") }.keyboardShortcut(",")
                }
                CommandGroup(replacing: .appTermination) {
                    Button("Quit Relay", action: delegate.model.quit).keyboardShortcut("q")
                }
            }
    }
}
