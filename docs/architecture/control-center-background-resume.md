# Explicit Control Center playback without opening the dashboard

2026-12-09 · `scratch/relay-v1-roadmap`

Implemented in two focused steps: the bounded coordinator and loopback tests,
then shared scene ownership and Control Center intent wiring.
Build label: `background-control-resume-20261209`.

## Problem and direction

The main Relay control already handled a live stream in the app process, but
reconnecting deliberately invoked foreground continuation and queued a request
for `ContentView`. The user wants the same explicit tap to connect to the last
trusted Mac and start sharing while remaining in Control Center.

The app-owned `RelayDashboardStore.shared` is the single state source for both
intents and the dashboard. A scene is no longer needed to initialize callbacks
or execute an explicit recovery action. Tests can still construct isolated stores
with their own transport and local preferences.

| Decision | Classification |
| --- | --- |
| Only an explicit playback action authorizes reconnect plus Start | LOCKED |
| One transport and state owner shared by UI and intents | LOCKED |
| Authenticate the last trusted Mac before requesting sharing | LOCKED |
| Await both sharing acknowledgement and media-ready/playing state | LOCKED |
| Overall 25-second deadline and finite UIKit background task | PROVISIONAL; actual system runtime may end sooner |
| Preserve WhenUnlockedThisDeviceOnly credential protection | LOCKED |
| Headless/cold-start Control Center and locked-device experience | EXPERIMENTAL until physical validation |

## Operation lifecycle

```mermaid
flowchart TD
    A[Explicit Resume control] --> B{Current live stream?}
    B -->|Yes| C[Apply exact-stream playback state]
    B -->|No| D[Load previous trusted Mac identity]
    D --> E[Resolve its Bonjour service and authenticate]
    E --> F[Request Mac sharing once]
    F --> G[Await acknowledgement and media readiness]
    G --> H[Complete intent; active audio owns playback runtime]
    D -->|No pairing or key unavailable| I[Return actionable error]
    E -->|Failure / timeout / cancellation| J[Clear operation and disconnect its session]
    F -->|Failure / timeout / cancellation| J
    G -->|Failure / timeout / cancellation| J
```

`resumeFromControl` creates a unique operation token before starting a connection.
It uses the existing identity-bound connection and protocol-v7 Start request. It
resolves the saved Bonjour service directly; no fake devices, extension-owned
socket, foreground browser, alternate trust store or background discovery loop
is introduced. An in-flight manual selection and a pending control action cannot
be displaced by another tap.

The operation remains pending while the Mac has acknowledged Start but media is
not yet ready. The receiver's actual ready and playing callbacks plus the matching
authenticated identity complete it; acknowledgement alone does not mean playback.
The timeout covers this entire operation, including the case where a successful
acknowledgement has already cleared the transport's own response timer.

Only this operation is exempt from cancellation on scene backgrounding. Ordinary
incomplete UI connections retain their existing cancellation behavior. Disconnect,
forgetting the selected Mac, a transport error, interruption, task cancellation,
or expiration clear pending Start authorization. Invalidate the token before
teardown invokes callbacks, so the continuation resumes once. Timeout and cancel
callbacks carry the token and cannot cancel a later operation.

A finite UIKit background task helps complete this user-requested transition;
it does not keep an idle connection alive indefinitely. Expiration cancels the
attempt. There is no silent-audio keepalive, Background App Refresh dependency,
automatic retry loop, or automatic sharing on app launch/foreground entry.

## Intent and security boundary

The main toggle uses `AudioPlaybackIntent` with background mode and awaits the
app-owned operation. It never calls `continueInForeground`. A Pause (`false`)
request without a live stream is a no-op; it never authorizes reconnect/start.
The older cached control action and the separate Resume Relay shortcut use the
same background playback bridge. The Devices shortcut still opens the device
list because choosing or pairing a different Mac requires that interface.

The app group contains presentation state only. Pairing keys remain in Keychain
with WhenUnlockedThisDeviceOnly protection. A missing record requires pairing
again; an inaccessible key returns unlock-and-retry guidance. This change cannot
promise reconnect while the phone is truly locked, grant Local Network permission
in the background, wake an unavailable Mac, or bypass Mac capture permission.
An already authenticated live stream retains its existing pause/resume path.

## Validation

Loopback TLS tests cover a store without a foreground scene, matching Hello,
one Start request, acknowledgement without readiness, media-ready completion,
backgrounding during validation, duplicate taps, competing manual work,
timeout, cancellation, late callbacks, wrong identity, revoked trust and missing
keys. Readiness callbacks in coordinator tests are injected after real TLS
communication; they are not evidence of physical audio or OS intent scheduling.
Intent tests cover background mode, no navigation request, disconnected Pause,
error propagation, the cached action and the separate Resume shortcut.

On 2026-12-09, all 37 iOS tests passed with zero failures and zero skips.
The final signed physical-iPhone build passed and its app/extension signatures
verified successfully. The final build produced no compiler warnings.
Physical Control Center launch and playback are not established by these tests.

Physical acceptance: with an unlocked phone and a previously authenticated Mac,
leave Relay, disconnect or let idle connectivity expire, then tap the main Relay
control. Confirm the dashboard does not appear, the trusted Mac reconnects and
sharing starts. Repeat with an app process launched by the system, with the phone
locked, with the Mac unavailable, and with capture permission denied. Check
existing connected Pause/Resume and that merely reopening Relay starts no audio.

References: [Apple: interactive intents and app-process execution](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities),
[AudioPlaybackIntent](https://developer.apple.com/documentation/appintents/audioplaybackintent),
[intent runtime modes](https://developer.apple.com/documentation/appintents/configuring-the-runtime-behavior-of-your-app-intents).
