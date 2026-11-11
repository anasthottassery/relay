# Encrypted datagram transport probe

This is step 2 of the [audio transport revision](../architecture/audio-datagram-plan.md).
Neither Relay app selects this transport yet. Existing installed builds still
use TCP for audio; the reported listening instability remains unresolved.

## What the experiment establishes

`RelayDTLSParameters` configures Network.framework DTLS 1.2 over UDP with a
256-bit pre-shared key and PSK-AES128-GCM-SHA256. The probe uses its own PSK identity
label. It requests no certificate-based authentication: PSK authentication is
required by the configured cipher suite and verified by the wrong-key test.
There is no plaintext or certificate-verification bypass fallback.

Actual local NWListener/NWConnection tests cover:

1. Matching keys reach ready and exchange two different datagrams intact: a
   three-byte marker and a deterministic 1,152-byte payload. The test checks both
   message boundaries and exact data, without assuming arrival order.
2. Different keys cannot reach ready or exchange application data during the
   three-second observation window. The listener must have reached ready first,
   so a failed listener cannot make this negative test pass.
3. Invalid key length is rejected before opening a socket.

Run from the repository root:

```sh
swift test --package-path RelayCore --filter RelayDTLSProbeTests
```

All three tests passed on the development Mac on 2026-11-12. This verifies a
local capability and authentication configuration. It does not validate iPhone
handshake behavior, a congested network, loss/reordering recovery, sound quality,
throughput, MTU discovery or a production threat model.

The complete package suite passed (83 tests), the signed Mac build passed, and
the iOS Simulator build passed. The simulator build verifies API compatibility;
it is not a cross-device DTLS handshake or audible playback test.

## Ownership and next boundary

The test's sockets are owned by one serial queue, and result observations use
a separate lock. The test does not hold that queue while waiting for network
callbacks. Cancellation is balanced for the client, accepted server and listener.
No capture permission, speaker output or user pairing secret is used: test keys
are fixed test-only bytes and each test binds a local ephemeral listener port.

The factory is in RelaySecurity because it depends on Apple's networking/security
frameworks. Pure media envelope/reassembly rules belong in RelayCore. The existing
TLS factory remains independent so the experimental protocol version and PSK
identity cannot accidentally alter the reliable control path.

Before platform integration, finish the stream-binding/key-derivation contract,
strict datagram codec and bounded reassembly tests. Then implement timed playout
and explicit loss concealment. DTLS encrypts/authenticates datagrams; it does not
make delayed or missing audio usable. Those are application responsibilities.

Reference: [Apple DTLS parameters](https://developer.apple.com/documentation/network/nwparameters/init(dtls:udp:))
