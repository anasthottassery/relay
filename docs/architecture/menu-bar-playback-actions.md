# Menu-bar playback actions

2026-11-28 — `scratch/relay-v1-roadmap`.

## Interaction contract

| State/action | Result |
| --- | --- |
| Mac normal click, disconnected | Opens the existing connection/pairing popover |
| Mac normal click, connected and ready | Explicitly starts sharing |
| Mac normal click, sharing | Requests iPhone listening pause |
| Mac normal click, paused | Requests iPhone listening resume |
| Mac normal click while waiting for confirmation | Ignored; no second command |
| Mac right-click or Control-click | Opens/closes the existing popover in every state |
| Mac menu Stop Sharing | Ends the media stream and restores Mac output |

The menu keeps pairing, settings, Open Relay, disconnect and Quit. The large logo
button now uses the same start/pause/resume action as a normal status-item click.
Stop Sharing remains a separate explicit action. Pause does not substitute Stop
Sharing, deliberately disconnect the phone, or restore sound on Mac speakers.

## State and protocol ownership

The Mac sends the existing protocol-v6 `listeningState` message with the active
stream UUID and an explicit desired `playbackPaused` value. This is a semantic
extension to v6; no new fields or audio-envelope changes were made. Updated iOS
accepts it only for its current stream, uses the same playback action as its own
controls, and reports actual receiver state. Missing flags and stale IDs do nothing.
Matching duplicate commands and failed audio activation are acknowledged too.
An actual transition already publishes state; a redundant acknowledgement is safe
because source playback commands are idempotent desired-state operations.

The Mac only changes its displayed paused state on the iPhone's state report.
A five-second wait bounds a missing acknowledgement, clears the pending UI and
shows an error; it does not retry or assume success. Older iPhone builds ignore
this request, so update both endpoints. Stop/disconnect cancels the wait. Calls,
route changes and iPhone-originated actions use the same state callback, keeping
the menu label and logo dimming in sync. Source-player control still happens only
after receiver state is received and retains its existing mute fallback.

This preserves existing pause resource behavior: iPhone playout stops while the
stream remains established, and Mac capture/datagram production can continue.
There is no new silent-audio background mechanism or guarantee that iOS will keep
a paused connection alive. Resume may require foregrounding/reconnecting if iOS
has suspended the session. No background auto-resume is added.

## Logo deployment

The supplied wide template asset is already in the Mac build. Inspection during
this work found a Relay process started before that asset update. Rebuilding or
opening an already-running app does not replace that process's loaded resources.
Quit the running app and launch the newly signed build to load the updated logo.
Do not delete older checkouts or modify other branches to solve this.

## Validation

The complete working-tree suites passed on 2026-11-28: 19 Mac tests (20 runs
including a parameterized case) and 19 iOS tests. Added coverage checks primary/
secondary click routing, no false pause success without a stream, exact stream
matching, duplicate desired-state requests, stale/missing-field rejection, and
acknowledgement when resume fails. Existing lifecycle and TLS tests still pass.
The Mac UI inspection tool failed with ScreenCaptureKit -3811, so physical
menu-bar gesture and end-to-end audible pause/resume acceptance remains pending.

Physical checks: disconnected normal click shows connection controls; right-click
works disconnected and connected; connect/start a clip, click to pause, then click
to resume. Verify Mac speakers stay muted during pause and the iPhone control
matches the Mac state. Pause on the iPhone and resume from Mac, then reverse it.
Try a call, repeated clicks and Stop Sharing during a pending request. Quit/reopen
and confirm the supplied logo is shown. Check screen-off behavior separately;
unit tests do not verify OS scheduling or physical audio.
