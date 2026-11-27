import SwiftUI
import WidgetKit

struct RelayListeningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: RelayControlSnapshot.kind, provider: Provider()) { state in
            ControlWidgetToggle("Relay", isOn: state.isOn && state.isFresh(),
                                action: RelayControlIntent(streamID: state.streamID ?? "")) { isOn in
                Label(isOn ? "Listening" : state.streamID == nil ? "Not connected" : "Paused", image: "RelayMark")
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
