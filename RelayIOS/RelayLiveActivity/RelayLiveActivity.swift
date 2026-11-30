import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct RelayLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        RelayListeningActivity()
        RelayListeningControl()
        RelayDevicesControl()
        RelayResumeControl()
    }
}

struct RelayListeningActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RelayActivityAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "laptopcomputer")
                    .font(.title2).foregroundStyle(.blue)
                    .frame(width: 44, height: 44)
                    .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Relay").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(context.isStale ? "Listening status may be out of date" : context.state.title)
                        .font(.headline)
                    Text(context.isStale ? "Use the control to check your current stream." : context.state.message)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
                RelayActivityButton(context: context)
            }
            .padding(16)
            .activityBackgroundTint(.black.opacity(0.06))
            .widgetURL(URL(string: "relay://listening"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Relay", systemImage: "laptopcomputer").font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) { RelayActivityButton(context: context) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.isStale ? "Listening status may be out of date" : context.state.title).font(.headline)
                        Text(context.state.message).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "laptopcomputer").foregroundStyle(.blue)
            } compactTrailing: {
                Image(systemName: context.state.paused ? "pause.fill" : "waveform").foregroundStyle(.blue)
            } minimal: {
                Image(systemName: context.state.paused ? "pause.fill" : "waveform").foregroundStyle(.blue)
            }
            .widgetURL(URL(string: "relay://listening"))
            .keylineTint(.blue)
        }
    }
}

private struct RelayActivityButton: View {
    let context: ActivityViewContext<RelayActivityAttributes>
    var body: some View {
        // Pausing permits app suspension; stale presentation is not evidence that
        // the stream ended. Keep the audio intent reachable and validate in-app.
        Button(intent: RelayListeningIntent(streamID: context.attributes.streamID, paused: !context.state.paused)) {
            Image(systemName: context.state.paused ? "play.fill" : "pause.fill")
                .font(.title3).frame(width: 44, height: 44)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(.blue)
        .disabled(context.state.paused && !context.state.canResume)
        .accessibilityLabel(context.state.paused ? "Resume Relay" : "Pause Relay")
    }
}
