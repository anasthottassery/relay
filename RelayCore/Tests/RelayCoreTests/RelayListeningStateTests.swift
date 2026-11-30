import XCTest
@testable import RelayCore

final class RelayListeningStateTests: XCTestCase {
    func testStreamScopedPlaybackCommandsRoundTrip() throws {
        let stream = UUID()
        for kind in [RelayControlMessage.Kind.listeningState, .sourcePlaybackStatus] {
            let message = RelayControlMessage(kind: kind, requestID: stream,
                playbackPaused: true, playbackStatus: "Listening muted; source could not be paused.")
            XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(message)), message)
            XCTAssertEqual(message.protocolVersion, RelayControlMessage.currentProtocolVersion)
        }
    }
    func testCallPausesAndRecommendedResumeRestoresPlayback() {
        var state = RelayListeningState(); state.start(); state.interruptionBegan()
        XCTAssertEqual(state.phase, .paused); XCTAssertTrue(state.canResume)
        state.interruptionEnded(shouldResume: true)
        XCTAssertEqual(state.phase, .playing)
    }
    func testOtherAudioRequiresUserResumeWhenSystemDoesNotRecommendIt() {
        var state = RelayListeningState(); state.start(); state.interruptionBegan()
        state.interruptionEnded(shouldResume: false)
        XCTAssertEqual(state.reason, .otherAudio); XCTAssertTrue(state.canResume)
        state.resume(); XCTAssertEqual(state.phase, .playing)
    }
    func testUserPauseBeforeOrDuringCallIsNeverOverridden() {
        for pauseBefore in [true, false] {
            var state = RelayListeningState(); state.start()
            if pauseBefore { state.pause() }
            state.interruptionBegan()
            if !pauseBefore { state.pause() }
            state.interruptionEnded(shouldResume: true)
            XCTAssertEqual(state.phase, .paused); XCTAssertEqual(state.reason, .user)
        }
    }
    func testUnplugAndActivationFailureRequireExplicitResume() {
        for reason in [RelayListeningState.PauseReason.routeChanged, .audioUnavailable] {
            var state = RelayListeningState(); state.start(); state.pause(reason: reason)
            state.interruptionEnded(shouldResume: true)
            XCTAssertEqual(state.phase, .paused)
            state.resume(); XCTAssertEqual(state.phase, .playing)
        }
    }
    func testLateInterruptionEndCannotRestartStoppedStream() {
        var state = RelayListeningState(); state.start(); state.interruptionBegan(); state.stop()
        state.interruptionEnded(shouldResume: true); state.resume()
        XCTAssertEqual(state.phase, .stopped)
        state.start(); XCTAssertEqual(state.phase, .playing); XCTAssertFalse(state.interruptionActive)
    }
    func testExplicitResumeCanRetryWithoutAnInterruptionEndNotification() {
        var state = RelayListeningState(); state.start(); state.interruptionBegan()
        XCTAssertTrue(state.canResume)
        state.resume()
        XCTAssertFalse(state.interruptionActive)
        XCTAssertEqual(state.phase, .playing)
        // Platform activation may still fail during a call. Failure must return
        // to a retryable pause, never force playing or wait for foreground entry.
        state.pause(reason: .audioUnavailable)
        state.interruptionEnded(shouldResume: true)
        XCTAssertEqual(state.phase, .paused)
        XCTAssertTrue(state.canResume)
        state.resume()
        XCTAssertEqual(state.phase, .playing)
    }
}
