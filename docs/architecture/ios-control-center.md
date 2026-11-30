# iPhone Control Center control

**Current behavior (2026-11-30, playback correction):** the main Relay tile is
again Pause/Resume. This supersedes the connection/Disconnect revision below.

## Main playback tile

- Listening: tap requests Pause on the exact live stream.
- Paused: tap requests Resume on that stream.
- Connected idle or disconnected: tap brings Relay forward and invokes explicit
  Resume recovery, connecting to the previous trusted Mac and requesting sharing.
  An unavailable Mac produces a bounded error; it is not shown as connected.
- A different replacement stream is not controlled by an old stream-specific
  action. Repeated SetValue requests express the same desired playback state.

The control uses AudioPlaybackIntent with dynamic foreground continuation: normal
playback commands run in the app process without opening the dashboard. Recovery
may require opening/unlocking Relay for Keychain and discovery. If iOS refuses
foreground continuation, the control reports an Open Relay recovery message.
The app remains authoritative; the snapshot now includes stream ID and playback
state, updated when listening changes, not only when connection state changes.

The earlier action identifier is retained for already-installed cached tiles;
its foreground execution now forwards to playback rather than disconnecting.
The extra Resume Relay shortcut remains for people who already added it, but is
no longer required for the main tile's reconnect/start behavior.

A custom live-device picker on **normal long press remains unsupported** by
public ControlWidget templates. Edit-mode configuration is not a live connection
picker. Relay devices remains the supported shortcut to the real foreground list.

Validation: all 27 iOS tests passed, including cached-action compatibility.
The final physical acceptance checklist is recorded with the device-invitation work. Check pause/resume on a real stream,
then idle disconnect -> main tile -> foreground reconnect/share. Check both an
existing installed tile and a freshly added tile; no on-device success is assumed.

## Connection action

The existing installed tile keeps its kind, but is now named **Relay connection**.
It displays Connected for a recently confirmed authenticated connection, even
when no audio stream exists. Tap opens the owning app and disconnects that exact
session. A stale action cannot disconnect a replacement connection. When no
session exists, tap opens the actual foreground device list; it does not choose
a device or start audio automatically. An old cached session displays Check
connection after 90 seconds, rather than pretending it is healthy.

The snapshot contains only session ID, peer display name and time. Transport
phase changes publish it; matched pongs refresh it at most once per 30 seconds.
Playback and Live Activity refreshes no longer overwrite connection state.
OpenIntent is intentional: idle connection management must execute in the owning
app, not a widget process or through audio-playback privileges. Consequently
Disconnect brings Relay forward and may require unlocking the phone.

Public ControlWidget APIs do not expose a custom live-device sheet on normal
long press. Long-press configuration in edit mode is system-owned. The supported
fallback is tap-to-open the real device list. The separate Relay devices shortcut
is retained. No fake nearby list, private API, background browsing or new
background entitlement is introduced.

Validation: all 22 iOS simulator tests passed on 2026-11-29, including a real
local TLS session test for idle connection status and rejection of a stale
disconnect action after reconnect. Physical Control Center checks remain pending:
connected idle shows Connected; tap disconnects; disconnected tap shows nearby
Macs; reconnect then invoke an old action without dropping the new session;
Live Activity pause/resume still works.

## Explicit Resume (2026-11-30)

Add the separate **Resume Relay** control to reconnect to the previous trusted Mac
and start sharing with one explicit action. It opens Relay (unlock may be required)
and follows [explicit Resume recovery](explicit-resume-recovery.md). Keeping Resume
separate avoids changing the connection tile's requested Disconnect behavior.
Normal long press still cannot show a custom live-device picker.

## Original implementation history

2026-11-27 — `scratch/relay-v1-roadmap`.

The existing widget extension now exposes **Relay listening**, a ControlWidget
toggle. Add it manually through iPhone Control Center → Add a Control → Relay.
The app cannot silently add or position a Control Center tile for the user.

## Behavior and boundary

On resumes the current connected stream; off pauses listening. This uses the same
AudioPlaybackIntent execution path and exact stream-ID validation as Live Activity
controls. An old tile cannot control a replacement stream. Repeated SetValue
requests are explicit desired-state commands, not blind toggles. Failed resume
and missing streams report errors rather than successful playback.

This does not remotely start Mac capture or reconnect a disconnected phone. Open
Relay to connect, then start Share Mac Audio on the Mac. A Control Center control
does not grant background persistence or bypass audio interruptions.

`group.mdat.Relay` shares only a small presentation record:
stream identifier, on/off state and timestamp. Both app and extension have the
App Group entitlement. It contains no pairing credentials or audio. Existing
listening-state updates and the existing 30-second activity refresh publish the
record and request a control reload. No additional heartbeat timer is introduced.
After 90 seconds without freshness, the tile does not display listening as on;
commands still validate against the live app session. UI reloads are system-managed
and are not proof of real-time delivery.

The control uses a custom symbol based on Relay's interlocking logo. Apple controls
the toggle's tint and transition; arbitrary app-style animation is not assumed in
Control Center. Mac controls reuse the original app-logo image and animate locally.

After a missing-logo report, the symbol moved to the shared resource folder so both
app and widget extension contain it. Small/medium/large variants are provided. The
primary ControlWidgetToggle label now supplies an explicit Image; its secondary
value label supplies status text only. A test loads the compiled asset as a UIKit
symbol at all three sizes. A device visual check remains necessary; asset loading
does not alone prove Control Center rendered it. If iOS retains the old tile
presentation after updating, remove and re-add Relay listening once.

## Validation

The iOS suite passed 16 tests, including compiled logo loading at three sizes, explicit SetValue dispatch, error
propagation, snapshot round trips, expiry and future timestamps. Device signing
and compilation succeeded. After reconnecting the unlocked iPhone over USB, the
updated build installed and launched successfully. Real Control Center logo
rendering and pause/resume actions still require an on-device check; installation
success is not visual acceptance.

On-device checklist: add the control, start a real stream, pause/resume repeatedly,
then lock the phone and repeat. End sharing and try a stale tile; it must not start
a new stream. Disconnect/reconnect and confirm an old tile cannot control the new
stream before its state refresh. Test interruption, denied audio activation and
disabled Live Activities. Verify the custom logo, on/off tint and accessibility
labels. No on-device success is claimed from simulator tests alone.

References: [Apple control templates](https://developer.apple.com/documentation/swiftui/controlwidget),
[Apple control guidance](https://developer.apple.com/design/human-interface-guidelines/controls),
[creating controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system).

The user-supplied logo replacement, conversion and validation are documented in
[Control logo assets](control-logo-assets.md).

## Device-list access (2026-11-28)

Control Center's normal tap on Relay listening continues to pause/resume the
current stream. Public ControlWidget APIs offer button/toggle templates and
configuration; a configurable control's long press in edit mode is system-owned.
They do not expose an arbitrary long-press sheet for a live nearby-device list.
We therefore do not present a fake AirPlay-style device picker or intercept the
system gesture.

A separate **Relay devices** control uses an `OpenIntent` in both app and extension
targets. It opens Relay and requests navigation to the actual dashboard device
list. Navigation is a one-shot in-memory request; no credentials or discovery
results are written into the extension. Existing foreground browsing, ranking,
trust, QR pairing and connect actions remain authoritative. Opening devices does
not automatically connect, start capture or resume audio. It dismisses dashboard
overlays and reveals the list, including on a cold launch.

The iOS suite passed 19 tests on 2026-11-28, including the new navigation-intent
check and receiver-command tests. The signed device build succeeded. Actual Control Center launching/scroll position
still needs an iPhone check: add Relay devices, use it with the app closed and
already open, then choose a real nearby Mac. Inspect both control sizes and the
logo, and pause/resume a real connected stream with Relay listening.

Apple references: [control configuration and long press](https://developer.apple.com/documentation/widgetkit/adding-refinements-and-configuration-to-controls),
[opening the app from a control](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system).
