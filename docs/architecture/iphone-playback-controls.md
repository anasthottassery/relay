# iPhone controls and Mac source playback

## Product contract

The iPhone Pause button and audio interruptions pause listening immediately.
The user also requested control of the source on the Mac, prioritizing VLC and
Chrome, with mute as the fallback. During pause the Mac capture tap remains
muted. Resume returns to fresh live audio and asks supported sources that Relay
paused to resume. This is not a recorded timeshift buffer.

| Decision | Classification | Boundary |
| --- | --- | --- |
| Pause playback without deliberately disconnecting the peer | LOCKED | Separate audio-session state from connection lifetime |
| Immediate listening mute regardless of source-control success | LOCKED | Permissions or an unsupported player must not delay silence |
| Resume only sources for which Relay holds a pause receipt | LOCKED | Never issue an unconditional global play/pause toggle |
| JXA adapters for VLC, Chrome HTML media and Music | PROVISIONAL | Validate installed versions and Automation permissions |
| Other apps, browser Web Audio, inaccessible embedded players | OPEN | Mute fallback; no claim of universal source pause |
| App Store distribution of Automation exceptions | OPEN | Current sandbox exceptions name only three target apps; distribution review is required |

## Control protocol v6

Both endpoints must update. `listeningState` carries `playbackPaused` and uses the
active stream UUID as `requestID`. Only a paired iPhone's current Mac media stream
can invoke Mac source controls. The Mac menu-bar control can now send a matching
`listeningState` request to that receiver; iOS replies with actual state before
Mac source controls run. See [Menu-bar playback actions](menu-bar-playback-actions.md). Missing flags and stale stream IDs are ignored.
`sourcePlaybackStatus` echoes the stream and paused flag with a short display
message. The iPhone ignores replies for a previous stream or opposite pause state.
The peer cannot supply an application ID, script, command, path or webpage code.
The earlier control-v5/media-v1 format is historical; media envelope v1 is unchanged.

## Source adapters and ownership

Only already-running VLC, Chrome and Music are considered. The scripts are bundled
with Relay; each request runs in a helper process with a 12-second deadline.
The helper is now `RelayPlaybackHelper`, built and signed as a separate command-line
target and embedded in `Contents/MacOS`. It uses OSAKit on its own main thread.
It accepts bounded JSON only and resolves the fixed adapter inside Relay's bundle;
it accepts neither executable script text nor arbitrary paths.
Repeated taps coalesce into one desired state. UI and audio workers never wait for
an Automation prompt. Ending sharing cancels pending work and forgets receipts;
it does not unexpectedly start another app's paused playback.

VLC exposes a toggle, so Relay checks `playing` before pausing, verifies that it
stopped playing, and saves the current item and position. Resume checks these
again. Music uses explicit pause/play with a matching track and position. These
APIs cannot atomically distinguish every concurrent user action, so they remain
best effort; no system-wide source-control guarantee is made.

Chrome examines at most 32 tabs in eight windows and 32 HTML audio/video elements
per tab. It saves a per-pause token inside each document and records only matching
tab/window IDs on the Mac. Resume verifies that the same element is still paused,
connected, on the same source and position. A play event clears Relay's ownership
so manual play/pause is not overridden. Navigation invalidates the document token.
Browser autoplay rules may reject a resume request; the UI says "requested".
Web Audio, cross-origin embedded players and custom player behavior may fall back
to mute. Receipts and media identifiers never travel to the iPhone or metrics.

## Permissions and UX

Keep the Mac sandbox and hardened runtime enabled. Explicit Apple-event exceptions
are scoped to VLC, Chrome and Music. macOS still asks for Automation consent.
Chrome additionally requires View → Developer → Allow JavaScript from Apple Events.
Relay does not enable it, request Accessibility access or send synthetic global
media keys. Denial/timeouts leave listening paused and show a fallback message.

The iPhone listening card offers Pause/Resume, explains interruptions and displays
the Mac's source-control result. Mac playback-control help explains supported
sources and links to Automation settings. The earlier iPhone-to-Mac proof of
concept remains available; these commands apply only to Mac-to-iPhone live audio.

## Validation

Shared tests cover state transitions, message round trips and keeping DTLS alive
while discarding paused audio. Mac JavaScriptCore tests execute the bundled adapter
logic against mock players: already-paused sources, duplicate requests, changed
items/positions, stale browser tokens and user playback changes. They do not prove
real app scripting permissions or installed-player compatibility. Device checks
must cover incoming calls, VLC/Chrome pause and resume, denied permissions and mute
fallback, followed by stop/reconnect and long-run audio testing.

### Failure diagnosis after device feedback

The user reported mute fallback even with Chrome's JavaScript setting enabled.
That is not evidence of a specific permission failure. Source results now show
the affected app and numeric Apple-event error codes, or a separate helper
failure/timeout. No active supported source is reported separately from script
failure. Scripts never expose raw error descriptions, because those can include
media paths or page URLs. A regression test injects an Automation denial and
checks that its numeric code survives without private text.

Validation: the Mac test result reports seven passed tests, zero failures and no
runtime warnings after this change. Actual source control remains unverified
until the device test supplies a source result; this diagnostic change alone
does not fix a denied permission or unsupported player.

### Signed helper correction for -10004

The user then reported Chrome `-10004` (Apple-event privilege error). The previous
`/usr/bin/osascript` child does not carry the two sandbox-inheritance entitlements
Apple requires. Replace it with our own helper with exactly `app-sandbox` and
`inherit` sandbox keys, inheriting the parent's existing three-target scope.
Do not disable Relay's sandbox or broaden the target allowlist. Automation consent
and Chrome's JavaScript setting still apply. This corrects a helper configuration
defect; a device retest is required to attribute and resolve the reported failure.

Xcode's test runner adds extra sandbox entitlements to embedded executables, which
makes an inheriting helper abort in `_libsecinit_appsandbox` before main. Adapter
tests therefore run under XCTest, while `tools/PlaybackHelperProbe.swift` verifies
the normal helper from a separately signed sandboxed probe app. Its unsupported
target exercises launch/OSA/JSON without sending Apple events. After tests perform
a clean normal build: an incremental build can retain the test-modified embedded
signature. Verify the final helper has only the two sandbox-inheritance keys.

The normal signed probe passed: OSAKit executed the bundled adapter in an
inheriting child, returned valid JSON and rejected an unsupported target without
Apple events. The seven adapter/capture tests also pass. Chrome/VLC permission
and playback behavior still require an actual Relay device test.

To repeat the probe, compile `tools/PlaybackHelperProbe.swift` as an executable
inside a temporary `.app` with a bundle identifier and `CFBundleExecutable`.
Embed an unchanged copy of the normally signed `RelayPlaybackHelper` under that
app's `Contents/MacOS` and the adapter under `Contents/Resources`. Sign the parent
with `app-sandbox` and Relay's scoped Apple-event entitlements, then launch through
Launch Services with the embedded helper path as its argument and stdout/stderr
redirected to temporary files. Expected output starts `PASS: signed helper`.
Launching the probe directly from an already sandboxed terminal agent or pointing
it outside its own bundle does not reproduce Relay's launch environment.

Earphone controls use the OS accessory/media-command route. Relay's adapters are
a provisional implementation, not an equivalent universal accessory. The public
`MPRemoteCommandCenter` API registers handlers for this app; it does not provide
an arbitrary-other-app command sender. A broader Mac media-key implementation
needs its own design and validation of target selection, toggle semantics,
permissions and distribution. It must not be silently mixed into explicit
pause/resume or claim success just because a key event was posted.

The implementation passed 109 shared tests and six Mac test functions (seven
executions including the parameterized capture case), with no runtime warnings
in the Mac test result. Both app builds pass. Signed Mac entitlements retain the
sandbox and scope source Automation to the three listed app IDs. Actual VLC and
Chrome permissions/behavior remain device acceptance checks, not mock-test claims.

References:
- [Apple: sandbox inheritance for child executables](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html)
- [Apple: error -10004](https://developer.apple.com/documentation/coreservices/erraeprivilegeerror)
- [Chromium: AppleScript and JavaScript permission](https://www.chromium.org/developers/applescript/)
- [VLC: scripting definitions](https://github.com/videolan/vlc/blob/3.0.x/modules/gui/macosx/Resources/vlc.scriptSuite)
- [Apple: NSAppleScript threading restriction](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/Multithreading/ThreadSafetySummary/ThreadSafetySummary.html)
