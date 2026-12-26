# Relay listening Live Activity

## Scope and ownership

The iPhone app owns listening, networking and ActivityKit lifecycle. A separate
`RelayLiveActivity` WidgetKit extension renders the Lock Screen, compact/minimal
Dynamic Island and expanded Dynamic Island presentations. The iPhone 13 uses the
Lock Screen presentation. The extension has no pairing secrets, audio engine,
network connection, App Group or push service.

The app and extension compile the same attributes and AudioPlaybackIntent sources
from `RelayActivityShared`. Activity state contains a stream UUID, paused/resume
availability flags and short status text. The app embeds and signs the extension;
`NSSupportsLiveActivities` is set in the app's plist.

## Mac menu bar mirroring

RelayMac creates one menu bar icon in [RelayAppDelegate](../../RelayMac/Relay/RelayAppDelegate.swift).
With iPhone Mirroring set up, macOS can also show the blue laptop from the
[iPhone Live Activity](../../RelayIOS/RelayLiveActivity/RelayLiveActivity.swift).
[Apple shows how macOS reuses the compact presentation](https://developer.apple.com/videos/play/wwdc2025/278/).
Ending the activity to remove that copy would also remove the iPhone controls.

To keep Pause and Resume on the iPhone and hide only Relay’s mirrored activity
on **macOS 27.3 or later**, open **System Settings → Menu Bar → Live Activities**
on the Mac. Turn off **Relay** with the iPhone badge. Leave the iPhone’s Live
Activities enabled and the Mac’s “Allow Live Activities from iPhone” switch alone.
That switch affects every iPhone app.

On earlier versions, including macOS 27.2.1, [Apple’s per-app Mac setting](https://support.apple.com/en-us/120684)
is unavailable. The iOS 27.2 SDK exposes no documented way for Relay to opt out
of just this mirror. Changing the compact artwork would still leave a menu bar item.

**Device check on macOS 27.3 or later.** Start sharing with Relay open on the
iPhone, then lock it. Pause and resume from the Lock Screen. Check that Relay’s
own Mac icon still works and the blue laptop stays hidden. Stop and start a new
stream to check that the setting persists. Verify another app can still mirror.

## Behavior

Start one activity for an accepted live Mac stream while Relay is foregrounded.
If sharing starts in the background, ask the user to open Relay; do not fail audio.
Update when playback pauses, resumes or is interrupted. End immediately on stream
end or actual disconnect. On a fresh process launch, remove orphaned activities
because that process has no surviving media connection to represent.

Updates serialize and coalesce across asynchronous ActivityKit calls. A 30-second
refresh gives content a 90-second stale date. If the app stops updating, the widget
labels status as potentially out of date but retains the playback button.
Pausing permits suspension, so stale presentation alone must not remove Resume.
This timer does not grant background execution. A user dismissal is respected for
that stream; Relay does not recreate the activity on every timer tick. Disabled
Live Activities or request failures leave in-app audio controls available.

Pause/Resume uses `AudioPlaybackIntent`, which iOS executes in the app process
and identifies to the system as an audio playback action.
The intent carries explicit desired state and the activity's stream UUID. The
transport rejects controls for a different or ended stream. Missing handlers and
rejected stream IDs produce an intent error rather than silently succeeding. Duplicate controls
are idempotent. A paused stream offers explicit Resume even if iOS never delivered
an interruption-end notification. Resume requests session activation; an ongoing
call may reject it, leaving a retryable pause and an intent error. Foreground entry
only refreshes presentation. See [interruption retry](../testing/interruption-retry.md).
No automatic playback is triggered by opening Relay.

### Resume follow-up (2026-11-19)

The user reports a visible Resume button that does nothing until reopening the
app. Switching to the playback-specific intent and propagating unavailable-stream
and audio-activation failures addresses deficiencies in the original action, but
does not by itself prove the device failure resolved. Separately, the stale UI
used to remove Resume after 90 seconds; that is corrected even though it was not
the immediate symptom reported. Retest while locked after both a short pause and
a pause longer than 90 seconds. Also verify an actual interruption and an ended
stream. Do not keep the app alive by playing silent audio during a pause.

The follow-up passed five iPhone unit tests with no failures or runtime warnings
on iOS 27.0 Simulator, including missing-handler, rejected-stream and failed
audio-action propagation. This is not proof of background resume on the phone.

The `relay://listening` link only opens the listening screen. It does not authorize
remote audio actions. Actual controls use the same state transition and source
control path as the in-app button.

## Decisions

| Decision | Status | Reason |
| --- | --- | --- |
| One listening state shared by app controls and Live Activity | LOCKED | Prevent UI and audio behavior from diverging |
| Stream-scoped, explicit pause/resume intents | LOCKED | Stale buttons must not toggle a new session |
| Local ActivityKit updates, no APNs service | PROVISIONAL | The running audio app already knows current state |
| 30-second refresh / 90-second stale date | PROVISIONAL | Bound stale presentation without frequent content updates |
| Long-call background suspension and OS-initiated disconnect recovery | OPEN | Live Activities cannot keep networking alive |

## Checks

Simulator/device builds must contain the signed `.appex` and matching bundle
version. iOS unit tests check interruption presentation, Codable payload size and
explicit intent forwarding. Real-device acceptance must verify Lock Screen
appearance, Pause/Resume, call interruption, user dismissal, disabled Live
Activities, Stop Sharing cleanup and stale buttons after reconnect. Simulator
compilation alone does not establish any of these physical-device outcomes.
The shared RelayIOS scheme now includes its unit-test target; previously its
Test action had no testables, so command-line tests could not run.
Its obsolete `RelayIOS.app/RelayIOS` test-host paths are corrected to the actual
`Relay.app/Relay` product in both build configurations.

Implementation validation (2026-11-19): the simulator build and signed physical
iPhone build succeeded, including the embedded widget extension. The iPhone unit
test target passed four tests (three Live Activity tests and the existing smoke
test), with zero failures and zero runtime warnings on iPhone 18 Pro / iOS 27.0
Simulator. Deep signature verification passed for the device app. These checks
do not replace the real-device acceptance above; that remains pending.

Learning checkpoint: an app extension is a separately built and signed product,
but it must share the app's state contract. Keep ownership of playback in the app;
pass an explicit desired state plus stream identity from the extension. The
shared transport lives for the app process, so a background Live Activity intent
does not depend on a SwiftUI view being present.

References:
- [Apple: AudioPlaybackIntent](https://developer.apple.com/documentation/appintents/audioplaybackintent)
- [Apple: displaying live data with Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
- [Apple: interactive widgets and Live Activities](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities)
