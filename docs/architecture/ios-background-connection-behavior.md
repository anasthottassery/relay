# iPhone background connection behavior

2026-11-28 — `scratch/relay-v1-roadmap`.

## Observed report and boundary

The user clarified that the reported disconnect occurs while **not sharing** and
outside the iPhone app. The dashboard deliberately disconnects idle or paused
sessions on background entry. This is not evidence that active playback crashed.
A saved-report transfer timed out, so no new device trace was used to establish an
active-playback failure. If active audio stops on lock, investigate it separately.

Active live playback uses AVAudioSession `.playback`, an AVAudioSourceNode engine,
and the declared `UIBackgroundModes` audio capability. Backgrounding does not stop
that active session. A call, route change, network failure or OS suspension can
still alter the state. Idle transport alone does not justify background audio,
and no silent-audio or keep-alive workaround is added.

## Changes

- The Ready status warns that idle connections close when Relay leaves the
  foreground. After idle/paused background cleanup, the dashboard explains why it
  disconnected and directs the user to choose the Mac again.
- The explanation survives ordinary foreground discovery updates, clears on an
  explicit connection attempt, successful connection or manual disconnect, and
  does not treat deliberate idle cleanup as a pairing/reliability failure.
- Diagnostics record `networkTerminationKind = backgroundIdle` and a specific
  termination detail before teardown. Ordinary control failures retain `control`.
- Initial appearance, deep links and scene-phase changes now use the same phase
  mapping: active enters foreground, background performs cleanup, and inactive
  does neither. Inactive can represent Control Center or a permission overlay.
- Reconnection stays idle. No lifecycle path starts or resumes audio implicitly.

## Validation

The iOS suite passed 20 tests. After preserving the explanation across repeated
background events, the focused dashboard suite passed all 5 tests. The signed
iPhone build succeeded. A dashboard regression test drives real store callbacks: playing + background
keeps the connected/sharing state; paused + background disconnects with an
explanation; a new connection clears the notice and stays idle; connected idle +
background closes cleanly. These are state tests, not physical background-audio
or operating-system scheduling tests.

Physical checklist: connect without starting audio, leave Relay, then return and
check the explanation. Reconnect and start a continuous clip; lock for 60 seconds
and switch to another non-audio app. Audio should continue. Pause, background and
return; the idle cleanup explanation should appear, with no automatic restart.
Also open Control Center and permission overlays briefly; a transient inactive
phase must not be treated as background entry.

Reference: [Apple playback category and background audio](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playback).
