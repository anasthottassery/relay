# iPhone interruptions and listening controls

## Why calls disconnected Relay

The SwiftUI view called `transport.disconnect()` on audio-session interruption
and headphone removal. That explicitly destroyed the paired TLS session. It was
an application policy error, not a requirement of AVAudioSession.

## Connection and playback are separate

RelayCore's `RelayListeningState` models listening intent without Apple APIs.
The iOS transport owns audio-session observations and applies that state to the
live receiver and renderer. Calls pause playback, flush pending audio and release
the playback audio-session lease. The paired connection and media association are
not deliberately cancelled. Received audio is discarded while paused and counted
as `intentionallyPausedPackets`, rather than playback overflow or concealment.

Resume rebuilds AVAudioEngine and its PCM ring, reactivates the audio session and
starts a fresh deadline timeline. Nothing accumulated during a call is replayed.
An interruption end automatically resumes only when iOS recommends resumption
and the user has not manually paused. A missing recommendation, removed audio
device or audio-service failure requires explicit Resume. Activation failure
stays paused with an actionable message, rather than disconnecting the peer.

This uses the interruption API available on the project's iOS 26.2 deployment
target. Newer iOS lifecycle APIs are not assumed to exist on the paired iPhone.
No silent-audio workaround is used to hold the process alive. iOS may suspend an
app during a long call or user pause; actual network loss remains distinct from
an audio interruption and still requires reconnection if the OS closes the flow.
A Live Activity does not grant background execution time.

The listening card now exposes Pause/Resume and explains why playback is paused.
Resume allows an explicit activation attempt even while the interruption marker
remains set; iOS retains authority to reject activation. See the
[missing-end notification fix](interruption-retry.md). Duplicate pause/resume
requests are idempotent and do not rebuild a running renderer. Local listening
pause is the immediate mute fallback; Mac source-app control is a separate layer.

The microphone/test-source path is stopped on interruption, but no longer tears
down the paired session. The initial iPhone-to-Mac audio proof of concept remains
available as a diagnostic path.

## Verification

Pure state tests cover recommended and non-recommended resume, user pause before
and during a call, route loss, activation failure and stale interruption-end
events after Stop. The encrypted transport test pauses before delivery, confirms
that data is discarded, then resumes fresh PCM on the same DTLS association.
The first implementation passed 108 shared tests (96 Core XCTest, 8 transport
XCTest, 4 Swift Testing security tests) and the signed iOS build.

Device acceptance still needs incoming and declined calls, another audio app,
headphone removal, lock-screen operation and a long interruption. Confirm that
the UI distinguishes paused audio from a disconnected peer, that user pause is
never overridden, and that Stop Sharing still ends media without losing pairing.

References:
- [Apple: handling audio interruptions](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions)
- [Apple: responding to interruptions](https://developer.apple.com/library/archive/documentation/Audio/Conceptual/AudioSessionProgrammingGuide/HandlingAudioInterruptions/HandlingAudioInterruptions.html)
