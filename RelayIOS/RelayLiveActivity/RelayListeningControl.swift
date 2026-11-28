import SwiftUI
import WidgetKit

struct RelayListeningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RelayControlSnapshot.kind, provider: Provider()) { state in
            ControlWidgetToggle(isOn: state.isOn && state.isFresh(),
                                action: RelayControlIntent(streamID: state.streamID ?? "")) {
                Label { Text("Relay") } icon: { Image("RelayMark", bundle: .main) }
            } valueLabel: { isOn in
                Text(isOn ? "Listening" : state.streamID == nil ? "Not connected" : "Paused")
                    .controlWidgetActionHint(isOn ? "Pause listening" : "Resume connected stream")
            }
        }
        .displayName("Relay listening")
        .description("Pause or resume your connected Mac’s audio. Open Relay to connect first.")
    }
    struct Provider: ControlValueProvider {
        var previewValue: RelayControlSnapshot { .init(streamID: "preview", isOn: false, updatedAt: Date()) }
        func currentValue() async throws -> RelayControlSnapshot { .read() }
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
