import ActivityKit
import Foundation
import RelayCore
import UIKit

/// One local activity per stream. Updates coalesce and serialize across awaits,
/// so a late update cannot resurrect an ended stream's presentation.
@MainActor final class RelayLiveActivityController {
    private struct Presentation {
        var streamID: UUID?
        var state: RelayListeningState
    }
    private var latest = Presentation(streamID: nil, state: .init())
    private var pending: Presentation?
    private var task: Task<Void, Never>?
    private var activity: Activity<RelayActivityAttributes>?
    private var dismissedStream: UUID?
    private var timer: DispatchSourceTimer?
    private var cleanedOrphans = false
    var onAvailability: ((String?) -> Void)?

    func update(streamID: UUID?, state: RelayListeningState) {
        RelayControlSnapshot(streamID: streamID?.uuidString, isOn: state.phase == .playing, updatedAt: Date()).write()
        latest = Presentation(streamID: streamID, state: state)
        pending = latest
        if streamID == nil { timer?.cancel(); timer = nil }
        else if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 30, repeating: 30)
            timer.setEventHandler { [weak self] in self?.refresh() }
            self.timer = timer; timer.resume()
        }
        drain()
    }

    func refresh() {
        RelayControlSnapshot(streamID: latest.streamID?.uuidString, isOn: latest.state.phase == .playing, updatedAt: Date()).write()
        pending = latest; drain()
    }

    private func drain() {
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            if !cleanedOrphans {
                cleanedOrphans = true
                for orphan in Activity<RelayActivityAttributes>.activities {
                    await orphan.end(nil, dismissalPolicy: .immediate)
                }
            }
            while let requested = pending {
                pending = nil
                await synchronize(requested)
            }
            task = nil
        }
    }

    private func synchronize(_ requested: Presentation) async {
        if let activity,
           activity.attributes.streamID != requested.streamID?.uuidString || requested.state.phase == .stopped {
            await activity.end(nil, dismissalPolicy: .immediate)
            self.activity = nil
        }
        guard let id = requested.streamID, requested.state.phase != .stopped else {
            dismissedStream = nil; onAvailability?(nil); return
        }
        if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
            dismissedStream = id; self.activity = nil
        }
        guard dismissedStream != id else { return } // Respect a user dismissing this stream's activity.
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            onAvailability?("Live Activities are disabled for Relay in iPhone Settings.")
            return
        }
        let state = Self.content(for: requested.state)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(90))
        if let activity { await activity.update(content) }
        else {
            guard UIApplication.shared.applicationState == .active else {
                onAvailability?("Open Relay to show listening on your Lock Screen.")
                return
            }
            do {
                activity = try Activity.request(attributes: RelayActivityAttributes(streamID: id.uuidString),
                    content: content, pushType: nil)
            } catch {
                onAvailability?("Live Activity could not start. Listening controls are still available here.")
                return
            }
        }
        onAvailability?(nil)
    }

    static func content(for state: RelayListeningState) -> RelayActivityAttributes.ContentState {
        let message: String
        switch state.reason {
        case .interruption: message = "Resume when your call or other audio finishes"
        case .otherAudio: message = "Resume when you’re ready"
        case .routeChanged: message = "Check your audio output before resuming"
        case .audioUnavailable: message = "Audio unavailable. Finish other audio, then try Resume."
        case .user: message = "Your Mac stays muted"
        case nil: message = "Mac audio on your iPhone"
        }
        return .init(paused: state.phase != .playing, canResume: state.canResume,
            title: state.phase == .playing ? "Listening to your Mac" : "Listening paused", message: message)
    }
}
