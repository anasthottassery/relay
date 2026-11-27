# iPhone Control Center control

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

## Validation

The iOS suite passed 15 tests, including explicit SetValue dispatch, error
propagation, snapshot round trips, expiry and future timestamps. Device signing
and compilation succeeded. Installation and real Control Center rendering/actions
require the paired iPhone to be reachable.
The installation attempt returned CoreDevice error 4016; device discovery then
reported the paired iPhone unavailable. The signed build is retained at
`/private/tmp/relay-controls-20261127/Relay.app` for installation when it reconnects.

On-device checklist: add the control, start a real stream, pause/resume repeatedly,
then lock the phone and repeat. End sharing and try a stale tile; it must not start
a new stream. Disconnect/reconnect and confirm an old tile cannot control the new
stream before its state refresh. Test interruption, denied audio activation and
disabled Live Activities. Verify the custom logo, on/off tint and accessibility
labels. No on-device success is claimed from simulator tests alone.

References: [Apple control templates](https://developer.apple.com/documentation/swiftui/controlwidget),
[Apple control guidance](https://developer.apple.com/design/human-interface-guidelines/controls),
[creating controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system).
