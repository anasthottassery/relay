# Mac menu device discovery and invitations

2026-11-30 — `scratch/relay-v1-roadmap`.

## User behavior

The Mac menu shows a bounded, scrollable list of nearby Relay iPhones, with a
Connect action. Primary click while disconnected opens that menu; right-click
opens it at any time. Primary click while connected retains Start/Pause/Resume.
Selecting a device connects it; it does not implicitly start audio.

A phone is available only while Relay is foregrounded, not already connected or
connecting, and has at least one successfully authenticated Mac in its trusted
registry. Open Relay on a paired iPhone to make it available. Mere QR import is
not enough: complete the first connection from the phone. Backgrounding removes
the advertisement; this does not cancel an established audio/control session.
Bonjour removals may take time to propagate, so stale rows can fail to connect.

The list is real discovery, not a list of remembered devices presented as online.
Names and IDs are untrusted discovery metadata. A phone paired only with another
Mac may appear, but this Mac's authentication will fail with pairing guidance.
The connected device name comes from the authenticated Relay hello message.

## Architecture

```mermaid
sequenceDiagram
    participant I as Foreground iPhone
    participant M as Mac menu
    I->>M: Bonjour receiver availability
    Note over I,M: User selects Connect on Mac
    M->>I: TLS-PSK invitation connection
    I->>M: Fresh challenge + receiver ID
    M->>I: Host ID + keyed proof for challenge and receiver
    I->>I: Check paired key, challenge, foreground and idle state
    I->>M: Invitation accepted
    I->>I: Withdraw receiver availability
    I->>M: Existing iPhone-to-Mac TLS connection + hello
    M->>I: Existing hello acknowledgement
    Note over I,M: Connected, audio idle until an explicit playback action
```

`RelayReceiverInvitationServer` and `RelayReceiverInvitationClient` are shared
network/security components. `RelayDashboardStore` owns iPhone advertisement
lifecycle and authorizes the callback into existing connection logic.
`RelayReceiverBrowser` parses, bounds, deduplicates and orders real Bonjour
results; `RelayMacModel` owns a single pending user selection and the menu reads
its published state. Views do not create sockets or infer connection success.

The service is `_relay-recv._tcp`, with a stable receiver UUID and bounded display
name in its TXT record. Both apps declare it in NSBonjourServices. The invitation
uses TLS 1.2 PSK, with separate PSK identities for each paired Mac; the existing
audio/control TLS configuration still uses its original identity and policy.
A new challenge for every invitation binds an HMAC-SHA256 proof to the host,
receiver and challenge. Keys never enter discovery TXT, UI, or logs. The phone
then resolves its trusted Mac's existing Bonjour identity; an invitation cannot
redirect it to an arbitrary host/IP supplied by the caller.

The existing host key is shared among devices paired to that Mac. This change
proves possession of that pairing key, not an independently provisioned
per-iPhone hardware identity. Receiver UUIDs are routing/display identifiers;
per-device credentials and revocation remain a separate security enhancement.

## Bounds and failure behavior

- At most four invitation channels and 64 paired keys per advertising iPhone.
- Maximum invitation JSON payload: 2 KiB; receive accumulator: 8 KiB.
- Eight-second channel deadline; eighteen-second Mac wait for the real session.
- One accepted invitation consumes availability. Busy/backgrounded receivers
  refuse a request; duplicate/replayed challenges do not authorize another dial.
- Wrong keys, malformed input, missing trust or unsupported invitation version
  close the invitation. Mac presents recovery guidance and permits explicit retry.
- Repeated menu taps cannot replace a pending device selection. A disappeared
  row cannot initiate a new request. Refresh recreates discovery after failure.
- Invitation acceptance alone never displays Connected: the normal Relay hello
  and transport remain authoritative. Existing control protocol v7 and audio
  framing are unchanged. iOS adds its receiver ID to the existing optional hello
  identity field; old peers without advertising support simply are not listed.

## Validation

On 2026-11-30, all 27 iOS tests and 22 Mac tests passed (23 Mac runs including parameterized
cases). The shared package passed 123 Core XCTest cases, 12 Security XCTest cases
and 9 Swift Testing cases. New coverage includes real localhost TLS invitations
with multiple paired keys, wrong-key/busy rejection, proof binding to the fresh
challenge/host/receiver, malformed discovery metadata and stale-row admission.
An initial listener-readiness race was found and fixed: a listener port is exposed
only after NWListener reports ready, never its preliminary zero port.

The restored main iPhone Control Center tile's behavior and compatibility path
are documented in [iOS Control Center](ios-control-center.md). A custom live-device
list on a normal iOS Control Center long press remains outside public WidgetKit
control APIs; Relay devices opens the actual foreground list instead.

The signed iPhone and Mac builds succeeded on 2026-11-30. Mac signature
verification passed and the updated Mac app was launched. The iPhone installation
initially failed with a developer-connection reset; after the user reconnected
and unlocked it, installation succeeded. Physical acceptance remains pending:
a successful install does not prove Control Center execution, Bonjour propagation,
or audible playback. Documentation and the separate discovery commit were
finalized on 2026-12-06 without claiming those manual checks had passed.

Physical acceptance:

1. Open Relay on a previously paired, disconnected iPhone. On the Mac, click its
   menu icon and connect from Available devices. Both apps must report Connected
   only after the normal handshake; audio must remain idle.
2. Start sharing, then use the main iPhone Relay tile to pause and resume. After
   an idle disconnect, tap the same tile to reconnect to the previous Mac and
   start sharing (unlock/foreground continuation may be required).
3. Leave or lock an idle/disconnected iPhone. Its advertised row should disappear;
   clicking a temporarily stale row must fail honestly. Reopen Relay and retry.
4. Try an unpaired Mac, repeated taps, Wi-Fi loss and a second iPhone while already
   connected. Verify pairing guidance, bounded errors and no displaced active peer.
5. Test both an existing Control Center tile and a freshly added tile. Normal
   long press has system-owned behavior; no custom picker is claimed.

References: [Apple Bonjour listener service](https://developer.apple.com/documentation/network/nwlistener/service-swift.struct),
[Apple pre-shared keys](https://developer.apple.com/documentation/security/sec_protocol_options_add_pre_shared_key(_:_:_:)),
[Apple control configuration](https://developer.apple.com/documentation/widgetkit/adding-refinements-and-configuration-to-controls).
