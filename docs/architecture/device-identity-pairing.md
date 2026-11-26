# Device identity and QR pairing

Implemented on `scratch/relay-v1-roadmap`, 2026-11-26.

## Decision

A display name is not a device identity. Each Mac persists a UUID and advertises
`Relay-<UUID>` through the existing Bonjour service. The QR payload is
`relay-pair:v2:<base64 JSON>` containing `id`, `name`, and the existing 32-byte
pairing secret. Base64 is encoding, not encryption: treat the QR as a credential.
Do not include its payload in logs, screenshots, analytics, or diagnostic reports.

The iPhone stores secrets in Keychain under the UUID. The local device registry
stores only identity, display name, and whether authentication previously succeeded.
Scanning creates a selectable, unverified registry entry. It becomes trusted only
after TLS authentication, protocol compatibility validation, and an exact match
between the scanned identity and the Hello acknowledgement's `deviceID`.

```mermaid
sequenceDiagram
    participant QR as Mac QR
    participant UI as iPhone dashboard store
    participant KC as Keychain
    participant Mac as Mac transport
    QR->>UI: UUID + name + secret
    UI->>KC: Save secret indexed by UUID
    UI->>Mac: Resolve Bonjour locator; establish existing TLS
    Mac-->>UI: Compatible Hello acknowledgement + UUID
    UI->>UI: Check expected UUID, then mark trusted
    UI->>UI: Connected, sharing idle
```

## Compatibility and limits

- `deviceID` is an optional additive control field; protocol version stays 6.
  Identity-bound connections require it. Legacy connections can still use the
  existing single credential and manually selected service; they do not earn a
  fabricated identity or participate in trusted suggestions.
- Old QR/manual pairing codes remain accepted. Copy Pairing Code on the Mac still
  supplies a legacy manual code; scan the new QR to obtain device identity.
- Bonjour is an untrusted locator. A matching advertisement alone never proves
  connection or trust. TLS protects the acknowledgement; it uses the existing
  shared-secret trust model, not independent per-client certificates.
- The host UUID survives key rotation. Removing host preferences requires pairing
  again. A rotated secret requires rescanning; there is no remote per-phone
  revocation or QR expiry protocol in this change.
- Keychain uses device-only, unlocked accessibility on iOS. Failure to load a
  device credential must not fall back to an unrelated legacy credential.
- Forget removes the credential, local history, and registry entry. It does not
  claim to revoke other phones on the Mac.

## Validation

Shared tests cover valid/invalid QR payloads, secret parsing and stable host IDs.
An iOS TLS integration test rejects a server with the right secret but wrong
identity, then accepts the matching identity. Existing legacy connection tests
remain passing. Mac QR decoding tests verify the generated image.

Physical acceptance: scan the updated Mac QR, verify its human-readable name,
connect, relaunch, and reconnect. Repeat with two Macs, rotate one Mac's secret,
and confirm the other pairing still works. These device scenarios are pending.
