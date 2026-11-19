import Foundation
import RelayCore
import Testing
@testable import Relay

@MainActor @Suite(.serialized) struct RelayLiveActivityTests {
    @Test func activityReflectsPlayingAndInterruptionWithoutOfferingUnsafeResume() {
        var state = RelayListeningState(); state.start()
        let playing = RelayLiveActivityController.content(for: state)
        #expect(!playing.paused)
        state.interruptionBegan()
        let interrupted = RelayLiveActivityController.content(for: state)
        #expect(interrupted.paused); #expect(!interrupted.canResume)
        state.interruptionEnded(shouldResume: false)
        #expect(RelayLiveActivityController.content(for: state).canResume)
    }

    @Test func activityPayloadRoundTripsWithinSystemSizeLimit() throws {
        var state = RelayListeningState(); state.start(); state.pause()
        let content = RelayLiveActivityController.content(for: state)
        let data = try JSONEncoder().encode(content)
        #expect(data.count < 1024)
        #expect(try JSONDecoder().decode(RelayActivityAttributes.ContentState.self, from: data) == content)
    }

    @Test func intentForwardsExplicitStateAndStreamRatherThanToggling() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        var calls: [(String, Bool)] = []
        RelayActivityActions.apply = { calls.append(($0, $1)) }
        _ = try await RelayListeningIntent(streamID: "test-stream", paused: true).perform()
        _ = try await RelayListeningIntent(streamID: "test-stream", paused: true).perform()
        #expect(calls.count == 2)
        #expect(calls.allSatisfy { $0.0 == "test-stream" && $0.1 })
    }

    @Test func unavailableStreamDoesNotReportSuccessfulControl() async {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        RelayActivityActions.apply = nil
        await #expect(throws: RelayActivityControlError.self) {
            _ = try await RelayListeningIntent(streamID: "old-stream", paused: false).perform()
        }
        RelayActivityActions.apply = { _, _ in throw RelayActivityControlError.streamUnavailable }
        await #expect(throws: RelayActivityControlError.self) {
            _ = try await RelayListeningIntent(streamID: "old-stream", paused: false).perform()
        }
        RelayActivityActions.apply = { _, _ in throw RelayActivityControlError.audioUnavailable }
        await #expect(throws: RelayActivityControlError.self) {
            _ = try await RelayListeningIntent(streamID: "current-stream", paused: false).perform()
        }
    }
}
