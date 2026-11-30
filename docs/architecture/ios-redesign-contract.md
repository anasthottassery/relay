# iOS redesign compatibility contract

Date: 2026-11-21. Branch: `scratch/relay-v1-roadmap`.

Implementation and acceptance evidence: [dashboard implementation](ios-dashboard-implementation.md)
and [device identity pairing](device-identity-pairing.md), updated 2026-11-26.

The original product proposal supersedes the later requirement to always stop
on backgrounding. The 2026-11-29 clarification also preserves established idle
and paused connections instead of deliberately disconnecting them. Preserve
active screen-off audio and the existing interruption
resume policy. Do not resume a lost stream merely after reconnect or app relaunch. The explicit
Resume action authorized on 2026-11-30 can reconnect and request a new sharing
stream; see [explicit Resume recovery](explicit-resume-recovery.md).

The user authorizes device identity in QR pairing, including the necessary Mac
and protocol integration. A random identity in a QR code is not authentication:
bind the expected identity to the authenticated Hello acknowledgement before
registering trust. Bonjour identity is a lookup hint, never proof of trust.

## Implementation boundaries

- One observable iOS presentation store owns intents and adapts transport events.
  Connection and sharing remain orthogonal; connected does not imply sharing.
- Preserve the current single active peer and original iPhone-to-Mac diagnostic
  source path. Move diagnostics behind debug-only UI.
- Device credentials must be indexed by stable device identity in Keychain before
  multi-device ranking is exposed. The existing single `iosPeer` credential cannot
  safely authenticate an arbitrary ranked list of Macs.
- Version the QR payload. Continue accepting legacy QR/manual codes through an
  explicitly identified legacy pairing path. Never silently assign a legacy secret
  to a different device identity.
- Keep ranking local with bounded daily history, an injected clock, deterministic
  ties, hysteresis and a frozen suggestion snapshot. One ordering feeds both views.
- Quick-connect only suggests available recognized devices; newly paired identities
  become recognized after actual authenticated compatibility validation.
- Use native scanner and sheet presentation. Do not claim QR expiry, remote decline,
  or individual revocation unless the protocol supplies those facts.
- Preserve active background listening. Stop foreground discovery in background;
  idle/paused connections may be suspended by iOS. No silent audio keepalive.

## Follow-ups and evidence requirements

Remote Start Sharing requires a new authenticated Mac command and capture-consent
handling. Until implemented and tested, the idle dashboard instructs the user to
start sharing on the Mac. Pausing iPhone playback currently discards incoming media
and releases its renderer, while Mac capture can continue. Suspending that sender
requires a coordinated Mac lifecycle change; a paused label does not prove zero
media traffic.

Identity, QR parsing, credential migration, ranking and state invariants require
automated tests. Camera operation, two real Macs, lock-screen listening, calls,
permission denial and power use require physical-device checks. No acceptance
claim follows from a mock device or successful build alone.
