# iOS dashboard implementation and acceptance

Implemented 2026-11-26 on `scratch/relay-v1-roadmap`.

## Ownership and data flow

`RelayDashboardStore` is the observable presentation owner. Views send intents;
they do not create connections or negotiate audio. Existing transport, browser,
audio engine, listening policy and Live Activity integrations remain responsible
for their platform work. The first successful iPhone-to-Mac audio proof of concept
remains achieved; its diagnostic source path remains available in Debug builds.

```mermaid
flowchart LR
    Dashboard[Dashboard / device list] -->|intents| Store[RelayDashboardStore]
    Popup[Quick-connect sheet] -->|intents| Store
    Scanner[QR scanner / manual input] -->|validated input| Store
    Store --> Transport[Existing RelayTransport]
    Browser[Existing Bonjour browser] -->|available peers| Store
    Transport -->|authenticated connection / listening events| Store
    Store --> Rank[Shared RelayDeviceRanking]
    History[Bounded local history] --> Rank
    Rank -->|one ordering| Store
    Store -->|published state| Dashboard
    Store -->|frozen top two| Popup
```

Connection and sharing are orthogonal. Only the transport's compatible,
authenticated connection event produces Connected. Connection does not start
sharing. Loss clears sharing; reconnect and relaunch never restart a lost stream.
Repeated Connect taps cannot replace the chosen in-progress peer. Cancelling a
developer-source negotiation invalidates its completion before it can start audio.

## Screens

- Dashboard: connection/listening status, pause/resume, available/unavailable
  device groups, contextual pin/forget, safe-area +. Following device feedback,
  status and devices now share one scroll view, with pull-to-refresh and no large
  Relay navigation heading. Group headings scroll with their content; there is
  no independently scrolling inner list or pinned Devices label.
- More menu: settings and permissions; Debug-only developer sources and diagnostics.
  Microphone, generated tone, bundled mono/stereo and imported file sources remain.
  Diagnostics retain metrics export and a live summary while the panel is open.
- Quick-connect: one or two available, trusted devices with usable credentials and
  no retry cooldown. Same ranking as the list. View All appears only above two
  eligible devices. No internal scrolling. The snapshot stays fixed while shown;
  an offline device retains its slot with disabled Connect, preventing a moving
  target. Connection failures remain visible. No fake devices exist in production.
- Scanner: full-screen native camera, glass Close, keyboard button, manual/paste
  entry sheet and pairing progress. The custom dark surround, dotted guide,
  scanning animation and flashlight were removed after device feedback. The
  keyboard button opens a dedicated sheet; dismissing it returns to scanning.
  Unsupported hardware and denied camera access use recovery text and Settings.
  Pairing waits at most 20 seconds, then permits retry from the list. Invalid QR,
  authentication and unavailable-Mac failures do not claim success.

## Ranking and persistence

Weights, decay, smoothing and hysteresis live in the existing pure shared policy.
History uses 30 daily buckets and at most 64 devices, with no event log or cloud
sync. An explicit pin can create an empty history record without inventing a
successful connection. Device registry and history use separate versioned local
archives; credentials stay in Keychain. Invalid archives reset safely.

Popup dismissal is a **global ten-minute cooldown persisted across relaunch**,
not a per-device timer. Failed connection attempts also exclude that device from
new suggestions for 30 seconds in the current process. Manual selection remains
possible. Sorting freezes during presentation/connection. Existing foreground
discovery retry remains bounded; connection retry is explicit, not automatic.

## Lifecycle and accessibility

Active listening retains the original screen-off behavior and interruption policy.
The user explicitly superseded the later proposal to always stop on background or
always disable interruption resume. Foreground discovery stops in background;
as of 2026-11-29, established idle/paused connections are retained too. Only
incomplete connection attempts are canceled. iOS can still suspend the app or
close a transport; no silent audio is added. See [background connection behavior](ios-background-connection-behavior.md). Audio-session
activation still belongs to explicit audio operations, not idle dashboard rendering.

The UI uses system fonts, native controls and lists, VoiceOver labels and a
connection announcement. Reduce Motion disables custom animations; Reduce
Transparency selects opaque controls/overlays. Glass controls have an availability
guard and material/system-background fallback. Low Power Mode is shown. Camera,
transport and discovery failures provide recovery guidance; Bluetooth is not
required. A browser failure alone cannot conclusively identify permission denial.

## Mac/protocol follow-ups

1. Remote Start Sharing needs an authenticated command and Mac capture-consent
   handling. The dashboard truthfully asks users to start sharing on the Mac.
2. Zero media transmission during pause needs coordinated Mac capture suspension
   and resume. Existing listening pause releases playback and discards incoming
   media; it does not prove that the Mac stopped sending.
3. Expiring QR codes, remote decline, individual client revocation and immediate
   trust-invalidated notifications need protocol support. They are not simulated.
4. Universal Mac source playback control remains limited by existing app support
   and permissions; source-control status is displayed without claiming a pause
   succeeded when it only muted listening.

## Verification and physical-device checklist

Automated evidence: 140 shared package tests passed (131 XCTest and 9 Swift
Testing); all 11 iOS simulator tests passed, including state invariants, corrupt
registry handling and identity-bound TLS; all 16 Mac tests passed (17 parameterized
runs). The final QR validation also passed its three targeted tests. Simulator,
physical-iOS and clean Mac builds succeeded. Mac signature and helper sandbox
inheritance were verified. The disconnected light-mode dashboard was visually inspected
in the simulator. This is not a claim of full device, accessibility or energy QA.

- Scan a current QR; verify name, authentication, idle connection, then start on Mac.
- Confirm legacy manual pairing, disconnect, forget, and rescan still work.
- With 1, 2, and 3+ real paired Macs: compare popup/list ordering, pin a low-ranked
  Mac, remove a shown Mac from the network, dismiss and relaunch within ten minutes.
- Tap Connect repeatedly, cancel, switch device after cancellation, test timeout,
  stale secret and Local Network denial; no false Connected or restarted audio.
- Play, pause/resume, lock/unlock, receive a call and disconnect. Check Live Activity
  controls, Mac mute/restore and existing interruption policy on physical devices.
- Deny/revoke camera access, open/dismiss manual entry, pair from the sheet and
  background scanning. Verify there is no custom mask, animation or torch button.
- Pull down to rediscover while disconnected; scroll through device groups and
  confirm status, Devices and group headings all move together.
- Check light/dark, largest Dynamic Type, VoiceOver, Reduce Motion and Reduce
  Transparency on the smallest supported screen. Check popup text remains usable.
- Run developer sources and export a report. Measure idle/playing energy with
  Instruments on device; no energy improvement is claimed without measurement.

## Learning sequence

### Empty available section — 2026-11-26

The Available card now uses the same filtered collections as its rows to decide
whether to appear. It is omitted when connected/connecting with no other rows,
instead of drawing an empty padded card. Disconnected discovery retains its
guidance. A legacy connection with no device groups also hides the orphaned
Devices heading. This is presentation-only; discovery still stops on connection.
Manual acceptance: connect the only paired Mac, confirm only its Connected card
remains, then disconnect and confirm discovery guidance returns.

### Compact idle status and unknown-device routing — 2026-11-26

Removed the fixed progress-control spacer: the controls stack now exists only
while it has content. Its appearance/disappearance uses the existing short status
transition and respects Reduce Motion. Idle/available states no longer reserve
empty connecting space above Devices.

An unidentified Bonjour service now opens QR/manual pairing. The presence of a
legacy Keychain secret is not evidence that it belongs to that service. Only
fresh manual code entry permits one explicit unidentified-device selection;
this permission is consumed by the attempt and cleared on background or opening
a new scanner flow. Recognized device connections retain their UUID-bound route.
A regression test verifies unknown-device selection opens the scanner without
reading transport credentials, and cannot interrupt an existing connection.
Manual check: tap a new Mac with an old pairing already stored, scan its QR, then
verify subsequent recognized-device taps connect directly. Also check idle versus
connecting spacing and fresh manual-code pairing.

### Stable connection status — 2026-11-26

The dashboard previously rendered raw transport, discovery and listening messages
in one label. Connect/disconnect produced several short-lived strings, including
ready-to-share copy during teardown. `statusDetail` now derives user-facing copy
from connection and sharing state. Raw messages remain available in diagnostics;
connection errors and listening errors retain separate recovery text. No timer
delays the actual connection state or keeps a lost connection looking connected.

Title/detail changes use a local 200 ms ease-in/out opacity transition, disabled
with Reduce Motion. Progress/actions use their natural size and animate with the
connection state (the later compact-status revision removed reserved blank space).
The former screen-wide sharing spring is removed so device rows
do not animate merely because listening changes. A regression test feeds rapid
transport/validation messages and a late stopped-listening event through the store
and checks stable copy without suppressing connected/disconnected transitions.
The iOS test suite passed. Physical rapid connect/cancel/disconnect and Reduce
Motion checks remain necessary to judge the animation on device.

### UI feedback revision — 2026-11-26

The mixed scrolling behavior came from a fixed status stack above a separate
List inside a navigation view with a collapsing title. A single ScrollView now
owns all dashboard content; only the menu and add-device control remain fixed.
Native pull-to-refresh calls the existing discovery refresh intent, which remains
disabled by its state guard while connected or connecting. The scanner's manual
sheet stops camera scanning while open and returns to scanning when dismissed.
Device and simulator builds passed for this layout revision, and the updated
dashboard was visually inspected in the simulator. No additional automated tests
were run for this presentation-only revision; physical gesture and camera checks
remain necessary.

Study identity first: locator versus authentication, backward-compatible fields,
and credential ownership. Then study the presentation store: event-derived state,
one active attempt, cancellation and lifecycle. Finally trace the shared ranking
and view intents. Review each commit with its tests and documentation rather than
treating the redesign as one large unexplained change.

## Explicit Resume recovery (2026-11-30)

Start listening now requests Mac capture over authenticated protocol v7. After
loss, Resume reconnects only the previous trusted Mac and then requests sharing.
Ordinary Connect / foreground / discovery remain idle. See [explicit Resume recovery](explicit-resume-recovery.md)
for request correlation, cancellation, tests and platform limits.

## Mac-initiated connection (2026-11-30)

A foreground, disconnected dashboard with an authenticated paired Mac advertises
receiver availability. A valid invitation from a paired Mac enters the existing
connection path with no queued sharing intent. Backgrounding withdraws availability;
it does not cancel an established connection. See [Mac device invitations](mac-device-invitations.md).
