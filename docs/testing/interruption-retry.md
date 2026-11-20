# Audit item 6 — explicit Resume without reopening Relay

Previously, `canResume` required an interruption-end notification. If iOS omitted
that notification after suspension, both app and Live Activity disabled Resume.
Foreground entry cleared the flag, making opening Relay an accidental requirement.

Now `canResume` means a paused stream can **request** activation. Explicit Resume
clears the stale interruption marker and enters the existing activation path.
The receiver remains gated and the player is stopped while activation is attempted.
Playing is published and media delivery enabled only after session acquisition and
engine start succeed. A rejection returns to a retryable `.audioUnavailable` pause;
the intent reports failure. This does not force audio through an ongoing call.

`RelayAudioSessionCoordinator` now requests `setActive(true)` on every acquisition:
an outstanding local lease does not prove that iOS left the session active. A failed
activation does not increment the new lease count. Foreground entry only refreshes
the Live Activity; it no longer changes interruption state or grants permission.

Automatic resume still follows the system recommendation and respects manual pause.
A failed explicit attempt becomes a deliberate pause, so a late end notification
cannot unexpectedly restart playback. Stop invalidates the stream, and the existing
stream-ID check rejects stale Live Activity actions. No background keepalive,
reconnection, source-control workaround or automatic retry timer is added.

Core tests cover the missing-end event, retry after activation failure, manual pause
before/during a call, normal recommended resume and late events after stop. Activity
tests verify the retry remains available and the existing intent-error tests verify
failure propagation. The seven listening-state tests pass. Physical call/Lock Screen
acceptance remains necessary; simulator tests cannot reproduce all system priorities.

Device check: share audio, receive/end a call, then Resume from the Live Activity
without opening Relay. During an active call, an activation refusal must leave Relay
paused and connected. After the call, a later explicit attempt must be possible.
If the network session itself was lost, this does not reconnect it (deferred item 3).

Apple documents [session activation priority](https://developer.apple.com/documentation/avfaudio/avaudiosession/setactive%3Aerror%3A)
and [interruption lifecycle behavior](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions).
The app still supports iOS 26.2, so this fix does not require the newer iOS 27-only
notification model.
