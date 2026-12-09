# Explicit Resume after connection loss

2026-11-30 — `scratch/relay-v1-roadmap`.

## Product decision

Keep an established idle connection while iOS permits it. If iOS or the network
closes it, an explicit **Resume** reconnects to the previous authenticated Mac
and requests Mac system-audio sharing. Foreground entry, unlocking, discovery,
ordinary Connect, and relaunch do not authorize starting audio.

This is recovery from loss, not a guarantee of indefinite background execution.
Background App Refresh schedules occasional work at the system's discretion; it
cannot keep an idle TCP receiver continuously executable. Relay does not add a
background-refresh task, silent audio, or an unrelated background entitlement.

## Evidence from the reported failure

The two iPhone reports saved on 2026-11-29 at 12:28:18 and 12:28:46 UTC recorded
`Network.NWError error 53 - Software caused connection abort`. Both had zero
sent/received audio packets and no negotiated format. Run durations were about
19.35 and 26.32 seconds; reported app states were inactive and background.
There were no RTT timeouts. This establishes a network-stack abort rather than
the earlier deliberate `backgroundIdle` cancellation. Error 53 (`ECONNABORTED`)
alone does not establish why the operating system aborted the socket. Suspension
is consistent with the user's lock/background reproduction, not a proven causal
trace. Do not blame internet-plan bandwidth or claim a permanent-connect fix.

## User flow

```mermaid
flowchart TD
    A[Explicit Resume] --> B{Already connected?}
    B -->|Paused| C[Resume current listening stream]
    B -->|Idle| F[Request Mac sharing]
    B -->|Playing| G[Keep playing]
    B -->|Disconnected| D[Load previous trusted Mac identity]
    D --> E[Resolve Bonjour service and authenticate TLS plus Relay session]
    E -->|Identity matches| F
    E -->|Unavailable or rejected| H[Show error; no audio starts]
    F --> I[Mac uses existing capture and stream negotiation]
    I -->|Capture ready| J[Normal iPhone playback state]
    I -->|Permission or startup failure| H
```

The dashboard exposes Start listening when connected idle and Resume on the
previous Mac after loss. As of 2026-12-09, the main Relay tile and separate
Resume Relay Control Center shortcut use an awaited **background AudioPlaybackIntent**
instead of foreground navigation. They reconnect to the previous trusted Mac and
request sharing without opening the dashboard when the system permits execution
and credentials are accessible. See [background resume](control-center-background-resume.md)
for cancellation, readiness and locked-device limits. Public ControlWidget APIs
still do not expose an arbitrary live-device list on normal long press.

Only the last successfully authenticated identity is stored in local preferences;
credentials remain in Keychain. Resume revalidates trust and authenticates that
identity, rather than choosing a newly ranked device or reusing an IP address.
Forgetting that Mac removes the recovery destination. Legacy pairing without a
verified identity does not qualify. After upgrading, connect once to establish
the previous-Mac record. The previous device survives relaunch; a pending Resume
intention does not. Repeated taps during connection/start are ignored.

## Protocol v7

Both apps must update together: the existing compatibility check rejects v6/v7
mixes with update guidance. No audio packet, codec, capture implementation or
media transport format changes.

- `startSharing`: a fresh request ID and the current authenticated `sessionID`.
  Only an explicit iPhone Start/Resume emits this command.
- `sharingStartResult`: echoes both IDs. A `rejectionReason` reports failure;
  no rejection means the Mac's capture startup completed.
- Mac admits requests only after hello and only for its current session. Repeated
  copies of the current request coalesce while pending or replay its result.
  Another request while pending is rejected. Delayed completion checks the
  connection object, session and request before sending a response.
- iPhone matches both IDs. A successful response alone does not label audio as
  playing; the existing receiver/listening state remains authoritative.
- Cancel while reconnecting/starting disconnects the session, clearing pending
  intent and stopping Mac capture/negotiation. Mac startup already has a 30-second
  deadline; iPhone adds a 35-second response deadline that tears down the session
  so a late capture result cannot silently revive abandoned work. A failed attempt
  requires another explicit tap; no unbounded reconnect loop is introduced.

The remote request uses the same Mac model startup method as Share Mac Audio,
including capture permission, Mac muting, error presentation and teardown. It
starts Relay sharing; it does not invent universal control of every source app.
If the movie/music itself is paused, its own playback may still need resuming.

## Validation and physical acceptance

Automated coverage includes authenticated TLS reconnect followed by exactly one
sharing request, foreground without a request, stale-session disconnect rejection,
wrong-session / pre-hello start rejection, duplicate start handling, permission
failure, cancellation, forgotten trust, and reportable protocol round trips.
On 2026-11-30, the iOS suite passed 26 tests and the Mac suite passed 21 tests
(22 runs including parameterized cases). The shared package passed 123 Core
XCTest cases, 9 Security XCTest cases and 9 Swift Testing cases. The signed iPhone
and Mac builds succeeded. The iPhone build installed; the Mac signature verified
and the updated Mac app was launched. iPhone auto-launch was rejected because
the device was locked; the user must unlock and open Relay. These results do not establish physical
screen-off recovery or audible playback; those checks remain pending.

Physical checklist:

1. Update both apps. Connect the paired Mac once without sharing. Lock the iPhone
   until the idle connection drops, unlock and tap Resume. Confirm reconnect and
   audible Mac audio without touching Share Mac Audio on the Mac.
2. Repeat using the main **Relay** tile and **Resume Relay** from Control Center.
   Confirm the dashboard stays closed on a permitted background start; unlock and
   retry if credentials are unavailable. Ordinary app opening / unlocking alone
   must never start audio.
3. Tap the main **Relay** tile while playing and paused; it must pause/resume.
   With no active stream, tap it to request background reconnect/start without opening Relay. Long press
   has only system-owned behavior; Relay devices opens the actual device list.
4. Turn off the Mac or deny capture permission. Confirm a bounded error, no false
   Sharing state, and successful retry after fixing the cause.
5. Cancel during reconnect and startup; confirm no late audio and restored Mac
   sound. Forget the previous Mac; Resume must require choosing/pairing again.
6. Check active screen-off audio, Pause/Resume on a live session, Mac menu-bar
   actions, and Stop Sharing. These still need actual-device listening checks.

References: [Apple background strategies](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app),
[Apple DTS on idle TCP and suspension](https://developer.apple.com/forums/thread/717396),
[Apple control configuration and long press](https://developer.apple.com/documentation/widgetkit/adding-refinements-and-configuration-to-controls).
