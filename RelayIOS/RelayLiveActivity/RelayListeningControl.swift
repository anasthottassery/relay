import SwiftUI
import WidgetKit

struct RelayListeningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RelayConnectionControlSnapshot.kind, provider: Provider()) { state in
            ControlWidgetToggle(isOn: state.playing == true && state.isFresh(),
                                action: RelayPlaybackControlIntent(streamID: state.streamID)) {
                Label { Text("Relay") } icon: { Image("RelayMark", bundle: .main) }
            } valueLabel: { isOn in
                Text(isOn ? "Listening" : state.streamID != nil ? "Paused" : "Resume")
                    .controlWidgetActionHint(isOn ? "Pause listening" : "Resume or reconnect to your last Mac")
            }
        }
        .displayName("Relay")
        .description("Pause or resume listening. When disconnected, reconnect to your previous trusted Mac and start sharing.")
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
        .description("Reconnect to your previous trusted Mac if needed and start listening without opening Relay.")
    }
}
