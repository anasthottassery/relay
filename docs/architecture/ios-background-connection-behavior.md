# iPhone background connection behavior

2026-11-29 — `scratch/relay-v1-roadmap`.

## Current recovery (2026-11-30)

The user reproduced idle loss after the deliberate-disconnect removal. Saved
reports show network-stack error 53, not app-requested background cleanup. The
new explicit Resume action reconnects to the previous trusted Mac and requests
sharing; foregrounding alone still starts nothing. See [explicit Resume recovery](explicit-resume-recovery.md)
for evidence, protocol v7, limits and physical acceptance. The earlier simulator
checks below did not prove physical background persistence.

## Product contract

An established connection is independent of sharing. Locking the iPhone or
switching to another app must not make Relay deliberately cancel that connection,
whether listening is idle, paused, or playing. The user explicitly requested this
behavior on 2026-11-29. It supersedes the earlier idle/paused background-disconnect
policy and its explanatory UI from 2026-11-28.

Background entry still stops foreground Bonjour discovery, dismisses discovery/
pairing UI, cancels pairing timeouts, and cancels incomplete connection attempts.
It does not tear down an established transport, activate an audio session, start
capture, manufacture silent audio, resume paused audio, or reconnect automatically.
Returning to the foreground leaves an existing idle session idle and a paused
session paused. The transient inactive phase remains separate from backgrounding.

## Operating-system boundary

This removes an app-initiated disconnect; it cannot guarantee perpetual idle
execution on iOS. iOS may suspend or terminate an idle app, and Wi-Fi/network
changes may invalidate the connection. Existing NWConnection failure/closure
callbacks remain authoritative and clear the dashboard's connection/sharing state.
If the connection was lost, foreground discovery can restart; reconnection does
not resume audio. No fake connected state or new background keepalive is added.

Active live audio continues to use the existing `.playback` audio session,
AVAudioSourceNode engine, and background-audio capability. This change does not
modify the audio pipeline or wire protocol. Normal transport ping/pong and failure
handling remain in place; no new timer or special background entitlement is used.
Starting Mac sharing while iOS has suspended the idle receiver is not guaranteed
to wake it. Physical-device acceptance must distinguish Relay canceling a session
from iOS denying execution; the latter remains a platform limitation.

## Implementation and validation

`RelayDashboardStore.setForeground(false)` now disconnects only when there is no
established connection. The obsolete backgroundIdle transport parameter and
idle-disconnect notices were removed. The Ready copy again describes a connected
receiver waiting for an explicit sharing action.

Regression tests cover an idle background/foreground cycle with no audio packets,
repeated background events, active and paused sessions, real transport-loss
callbacks, manual disconnect, reconnect remaining idle, and cancellation of an
incomplete connection with pairing/discovery UI dismissed. These tests verify the
state and teardown decisions, not how long a physical iPhone remains executable.

Validation: all 21 iOS simulator tests passed, with zero failures. The signed
iPhone build succeeded and was installed on the paired iPhone 13. Physical
idle/paused lock-screen persistence has not yet been verified.

Device checklist: connect without sharing; go Home and return, then lock for
60 seconds and unlock. Confirm the Mac remains connected if iOS retains the
transport. Repeat paused and actively playing. Verify no audio starts on unlock.
Finally switch Wi-Fi off or quit the Mac app and verify actual connection loss
clears the UI. Record exact OS/network errors if a long idle lock still drops it.

Reference: [Apple background execution sequence](https://developer.apple.com/documentation/uikit/about-the-background-execution-sequence).
