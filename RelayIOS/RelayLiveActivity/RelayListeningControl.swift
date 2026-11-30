import SwiftUI
import WidgetKit

struct RelayListeningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RelayConnectionControlSnapshot.kind, provider: Provider()) { state in
            ControlWidgetButton(action: RelayConnectionIntent(sessionID: state.sessionID)) {
                Label { Text("Relay") } icon: { Image("RelayMark", bundle: .main) }
            } actionLabel: { _ in
                Text(state.status())
                    .controlWidgetActionHint(state.sessionID == nil ? "Open available devices" : "Open Relay and disconnect")
            }
        }
        .displayName("Relay connection")
        .description("See your connection. Tap to disconnect, or open Relay to choose an available Mac.")
    }
    struct Provider: ControlValueProvider {
        var previewValue: RelayConnectionControlSnapshot { .disconnected }
        func currentValue() async throws -> RelayConnectionControlSnapshot { .read() }
    }
}

/// Public WidgetKit controls cannot supply a custom long-press device browser.
/// This companion control opens the app's actual foreground discovery list.
struct RelayDevicesControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "RelayDevicesControl") {
            ControlWidgetButton(action: RelayDevicesIntent()) {
                Label("Relay devices", systemImage: "laptopcomputer.and.iphone")
            }
        }
        .displayName("Relay devices")
        .description("Open Relay to choose a nearby Mac or pair a new one.")
    }
}


struct RelayResumeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "RelayResumeControl") {
            ControlWidgetButton(action: RelayResumeIntent()) {
                Label { Text("Resume Relay") } icon: { Image("RelayMark", bundle: .main) }
            }
        }
        .displayName("Resume Relay")
        .description("Open Relay, reconnect to your previous trusted Mac if needed, and start listening.")
    }
}
