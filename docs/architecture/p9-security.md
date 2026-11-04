# P9 — Security, protocol hardening, and release boundary

## Decision status

| Decision | Status | V1 contract |
|---|---|---|
| Pairing secret | **LOCKED** | The Mac creates a random 256-bit secret, stores it in Keychain, and shows it as a grouped hexadecimal code for out-of-band entry on one iPhone. |
| Transport protection | **LOCKED for V1** | Network.framework TCP uses TLS 1.2 PSK with `TLS_PSK_WITH_AES_128_GCM_SHA256`; plaintext fallback is forbidden. |
| Deployment boundary | **LOCKED** | V1 is for one trusted iPhone and one Mac on a local network. Internet-facing and multi-user deployments are out of scope. |
| Forward secrecy | **OPEN** | The current static PSK cipher does not provide it. Revisit the security design before broader deployment. |
| Device release verification | **OPEN** | Pairing, discovery, audio routes, full-duplex stability, reconnect behavior, and sustained resource use still require physical-device evidence. |

## Transport security

Relay uses TLS 1.2 PSK with the `TLS_PSK_WITH_AES_128_GCM_SHA256` cipher suite over Network.framework TCP. It uses a 256-bit pre-shared key. The key is generated on the Mac using the Security random-byte API, stored in the Mac Keychain, and shared with the intended iPhone using a grouped 64-character hexadecimal pairing code. The iPhone validates the code and stores the same secret in its Keychain. Both sides configure the same PSK identity and cipher suite; there is no plaintext fallback.

This is a deliberate V1 platform compromise. Apple's Network.framework PSK API does not support TLS 1.3, so Relay pins TLS 1.2 and the PSK cipher suite. This static PSK mode authenticates possession of the pairing secret and encrypts the connection, but it does not provide forward secrecy. Keep pairing codes private and only use Relay on a trusted local network. A future security review should revisit certificate-based TLS or a key agreement with forward secrecy before internet-facing or multi-user use.

`RelaySecurity` keeps Keychain and TLS setup outside the platform-independent `RelayCore` protocol module. The Mac stores its item in the user's standard login Keychain; iOS uses its Data Protection Keychain with `WhenUnlockedThisDeviceOnly`. The Mac deliberately avoids opting into the Data Protection Keychain because that path requires a signed Keychain access-group entitlement in this development setup. Items are not synchronized through iCloud. The pairing code is not included in logs or metrics. Rotating the Mac code closes an active session, replaces the host secret, and restarts the listener; every peer must be paired again.

Pairing authenticates possession of the shared secret. A person must transfer the code through a trusted out-of-band path and keep it private. Relay V1 is intended for one trusted iPhone paired to one Mac on a local network; it is not an internet relay or multi-user key-management system.

## Protocol hardening

- TCP frame lengths are bounded before buffering.
- Packet decoding rejects unsupported envelope versions/types, oversized frames, truncated headers/payloads, and trailing bytes beyond the declared payload.
- Control JSON is capped at 16 KiB before decoding; unknown message kinds fail decoding.
- Audio packets must match negotiated channel/frame boundaries and maximum payload size.
- A stream end is correlated with its negotiated request ID; stale ends and format responses are ignored.
- Audio queues are bounded, and stream/request/sequence/buffer state is independent by direction.

## Privacy and diagnostics

Relay does not record audio payloads in logs or metrics. Metrics report byte and packet counts, decode and send/receive errors, sequence discontinuities, buffer behavior, round-trip times, resource samples where available, format context, and run duration. Reports contain a peer session identifier but no pairing key.

## Release boundary

Automated package tests and both platform builds run in CI. Device-only verification remains a release gate: Bonjour permissions and discovery, Keychain pairing, TLS 1.2 PSK interoperability, audio route behavior, full-duplex stability, disconnect/reconnect, and sustained resource use must be exercised on a physical iPhone and Mac.

The host allows one pending or active peer. A new inbound socket cannot replace the current connection before authentication. Each side cancels a connection that does not complete secure setup within eight seconds, so an invalid pairing code cannot leave the Relay UI stuck in a connecting state indefinitely.

Until that device procedure passes and its reports are reviewed, Relay is a development build, not a production-stability claim. The P9 test procedure records the evidence needed for a V1 release.

The current TLS 1.2 PSK configuration does not provide forward secrecy. Treat this as a local-network V1 security boundary and revisit it before any broader deployment.
