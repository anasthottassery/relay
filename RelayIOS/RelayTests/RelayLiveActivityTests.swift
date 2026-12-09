import Foundation
import AppIntents
import RelayCore
import Testing
import UIKit
@testable import Relay

@MainActor @Suite(.serialized) struct RelayLiveActivityTests {
    @Test func remotePauseUsesExactStreamAndAcknowledgesDuplicateRequests() {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let stream = UUID()
        var values: [Bool] = []
        var acknowledgements = 0
        RelayActivityActions.apply = { id, paused in
            #expect(id == stream.uuidString)
            values.append(paused)
        }
        for paused in [true, true, false] {
            RelayActivityActions.handleRemoteRequest(streamID: stream, paused: paused, activeStreamID: stream) {
                acknowledgements += 1
            }
        }
        #expect(values == [true, true, false])
        #expect(acknowledgements == 3)
        RelayActivityActions.handleRemoteRequest(streamID: UUID(), paused: false, activeStreamID: stream) { acknowledgements += 1 }
        RelayActivityActions.handleRemoteRequest(streamID: stream, paused: nil, activeStreamID: stream) { acknowledgements += 1 }
        RelayActivityActions.handleRemoteRequest(streamID: stream, paused: false, activeStreamID: nil) { acknowledgements += 1 }
        #expect(values.count == 3)
        #expect(acknowledgements == 3)
    }

    @Test func failedRemoteResumeStillReportsActualState() {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let stream = UUID()
        var acknowledged = false
        RelayActivityActions.apply = { _, _ in throw RelayActivityControlError.audioUnavailable }
        RelayActivityActions.handleRemoteRequest(streamID: stream, paused: false, activeStreamID: stream) { acknowledged = true }
        #expect(acknowledged)
    }

    @Test func devicesControlRequestsNavigationWithoutPlayback() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original; RelayControlNavigation.shared.devicesRequest = nil }
        var playbackCalls = 0
        RelayActivityActions.apply = { _, _ in playbackCalls += 1 }
        RelayControlNavigation.shared.devicesRequest = nil
        _ = try await RelayDevicesIntent().perform()
        #expect(RelayControlNavigation.shared.devicesRequest != nil)
        #expect(playbackCalls == 0)
    }

    @Test func resumeShortcutAwaitsBackgroundRecoveryWithoutNavigation() async throws {
        let original = RelayPlaybackControlActions.apply
        let originalResume = RelayPlaybackControlActions.resumePrevious
        defer {
            RelayPlaybackControlActions.apply = original
            RelayPlaybackControlActions.resumePrevious = originalResume
            RelayControlNavigation.shared.resumeRequest = nil
        }
        var resumes = 0
        RelayPlaybackControlActions.apply = { _, _ in false }
        RelayPlaybackControlActions.resumePrevious = { resumes += 1 }
        RelayControlNavigation.shared.resumeRequest = nil
        _ = try await RelayResumeIntent().perform()
        #expect(resumes == 1)
        #expect(RelayControlNavigation.shared.resumeRequest == nil)
        #expect(RelayResumeIntent.supportedModes == [.background])
    }

    @Test func mainPlaybackIntentRecoversInBackgroundAndNeverReconnectsForPause() async throws {
        let original = RelayPlaybackControlActions.apply
        let originalResume = RelayPlaybackControlActions.resumePrevious
        defer {
            RelayPlaybackControlActions.apply = original
            RelayPlaybackControlActions.resumePrevious = originalResume
        }
        var resumes = 0
        RelayPlaybackControlActions.apply = { _, _ in false }
        RelayPlaybackControlActions.resumePrevious = { resumes += 1 }
        let intent = RelayPlaybackControlIntent(streamID: nil)
        intent.value = false
        _ = try await intent.perform()
        #expect(resumes == 0)
        intent.value = true
        _ = try await intent.perform()
        #expect(resumes == 1)
        #expect(RelayPlaybackControlIntent.supportedModes == [.background])
        #expect(RelayControlNavigation.shared.resumeRequest == nil)
        RelayPlaybackControlActions.resumePrevious = { throw RelayControlResumeError.timedOut }
        await #expect(throws: RelayControlResumeError.self) { _ = try await intent.perform() }
        RelayPlaybackControlActions.resumePrevious = nil
        await #expect(throws: RelayConnectionControlError.self) { _ = try await intent.perform() }
    }

    @Test func controlLogoLoadsAsASymbolAtControlSizes() throws {
        for scale in [UIImage.SymbolScale.small, .medium, .large] {
            let image = try #require(UIImage(named: "RelayMark", in: .main,
                with: UIImage.SymbolConfiguration(pointSize: 24, weight: .regular, scale: scale)))
            #expect(image.isSymbolImage)
            #expect(image.size.width > 0 && image.size.height > 0)
        }
    }
    @Test func playbackControlUsesExplicitStateAndRequestsRecoveryWithoutALiveStream() throws {
        let original = RelayPlaybackControlActions.apply
        defer { RelayPlaybackControlActions.apply = original }
        var commands: [Bool] = []
        RelayPlaybackControlActions.apply = { id, playing in
            guard id == "live" else { throw RelayActivityControlError.streamUnavailable }
            commands.append(playing); return true
        }
        #expect(try RelayPlaybackControlActions.perform(streamID: "live", playing: false))
        #expect(try RelayPlaybackControlActions.perform(streamID: "live", playing: false))
        #expect(try RelayPlaybackControlActions.perform(streamID: "live", playing: true))
        #expect(commands == [false, false, true])
        #expect(throws: RelayActivityControlError.self) {
            try RelayPlaybackControlActions.perform(streamID: "old", playing: true)
        }
        RelayPlaybackControlActions.apply = { _, _ in false }
        #expect(try !RelayPlaybackControlActions.perform(streamID: nil, playing: true))
        RelayPlaybackControlActions.apply = nil
        #expect(try !RelayPlaybackControlActions.perform(streamID: nil, playing: false))
    }
    @Test func cachedConnectionIntentRecoversWithoutForegroundNavigation() async throws {
        let original = RelayPlaybackControlActions.apply
        let originalResume = RelayPlaybackControlActions.resumePrevious
        let snapshot = RelayConnectionControlSnapshot.read()
        defer {
            RelayPlaybackControlActions.apply = original
            RelayPlaybackControlActions.resumePrevious = originalResume
            snapshot.write()
            RelayControlNavigation.shared.playbackRequest = nil
        }
        var resumes = 0
        RelayPlaybackControlActions.apply = { _, _ in false }
        RelayPlaybackControlActions.resumePrevious = { resumes += 1 }
        RelayConnectionControlSnapshot.disconnected.write()
        RelayControlNavigation.shared.playbackRequest = nil
        _ = try await RelayConnectionIntent().perform()
        #expect(resumes == 1)
        #expect(RelayControlNavigation.shared.playbackRequest == nil)
        #expect(RelayConnectionIntent.supportedModes == [.background])
    }
    @Test func connectionStatusDoesNotConfuseIdleWithDisconnectedOrTrustStaleData() throws {
        let now = Date()
        let snapshot = RelayConnectionControlSnapshot(sessionID: "session", peerName: "Mac", updatedAt: now)
        #expect(snapshot.status(at: now) == "Connected")
        #expect(snapshot.isFresh(at: now.addingTimeInterval(89)))
        #expect(snapshot.status(at: now.addingTimeInterval(90)) == "Check connection")
        #expect(snapshot.status(at: now.addingTimeInterval(-1)) == "Check connection")
        #expect(RelayConnectionControlSnapshot.decode(try JSONEncoder().encode(snapshot)) == snapshot)
        #expect(RelayConnectionControlSnapshot.decode(Data("broken".utf8)) == .disconnected)
        #expect(RelayConnectionControlSnapshot.decode(nil) == .disconnected)
        #expect(RelayConnectionControlSnapshot.disconnected.status(at: now) == "Not connected")
    }
    @Test func activityOffersExplicitActivationRetryAfterInterruption() {
        var state = RelayListeningState(); state.start()
        let playing = RelayLiveActivityController.content(for: state)
        #expect(!playing.paused)
        state.interruptionBegan()
        let interrupted = RelayLiveActivityController.content(for: state)
        #expect(interrupted.paused); #expect(interrupted.canResume)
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
