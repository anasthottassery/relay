# Live audio delivery: transport revision

Status: **PROVISIONAL direction**, with an **EXPERIMENTAL** DTLS implementation.
The scratch branch now integrates this candidate for Mac system audio. It is not
release-qualified. The first device run improved awake playback, but subsequent
tests still show breakup both awake and with the display off.
The verified render-ring run narrowed the dominant failures to late media delivery;
the current [media scheduling experiment](../testing/media-delivery-scheduling.md)
is separately identified and failed listening acceptance, including the 2026-11-18
test. Paired packet timing now shows delivery bursts before the application;
5 GHz reduced them, but long-run listening acceptance still fails.

## Problem and evidence

Relay's product is Mac system audio heard on an iPhone as wireless headphones.
Local Mac audio is suppressed during sharing and restored on stop. The user has
confirmed those routing behaviors. The earlier iPhone-to-Mac transmission also
remains an achieved proof of concept. Continuous listening is still failing.

The 2026-11-12 same-router tests showed regular capture and short Mac processing
times, but receive bursts, playback drops, and sender queue exhaustion. The
network-priority experiment did not meet the acceptance test. Its TCP report
recorded 14,032 retransmitted bytes out of 1,681,114 sent transport bytes and
59 ms smoothed RTT. These are session measurements, not an attribution of every
dropout to radio loss. The iPhone's audio-only enqueue maximum was 21.27 ms while
its largest audio arrival gap was 234.63 ms; 128 of 449 audio chunks were dropped
by the playback bound. See the [investigation](../testing/listening-timing-investigation.md).

TCP preserves ordered delivery: subsequent audio can be held behind missing bytes.
The current application then encounters either stale bursts or an empty player.
Reliable delivery cannot make already-late samples useful. Increasing the buffer
would trade more latency for tolerance; priority hints did not solve this test.

## Decisions and boundaries

| Decision | Status | Reason / remaining evidence |
| --- | --- | --- |
| Keep authenticated reliable control separate from live media | PROVISIONAL | Preserve pairing, negotiation, stop and diagnostics while evaluating datagram media |
| Require encryption and authenticated peers on every audio path | LOCKED | No plaintext fallback or trust-all certificate callback |
| Bound memory, queued audio age and unauthenticated work | LOCKED | A slow or hostile peer must not create unbounded allocation or delay |
| Use Network.framework DTLS 1.2 PSK as the first datagram candidate | EXPERIMENTAL | Local handshake and payload tests precede cross-device validation |
| Bind a fresh media key and media connection to one negotiated stream | PROVISIONAL | Protocol v5 sends a random 256-bit stream key over the paired TLS connection; see implementation contract below |
| Keep Float32 PCM initially for comparison | PROVISIONAL | Isolate transport behavior before codec changes; bandwidth is still approximately 3.07 Mbit/s for stereo at 48 kHz |
| Datagram application payload ceiling of 1,152 bytes | PROVISIONAL | Leaves space for UDP/IP and DTLS framing; validate real paths and IPv6 |
| Render by a sample timeline; expire late audio and conceal gaps | LOCKED behavior | Datagram delivery alone does not provide usable playback |
| Codec, target latency and quality thresholds | OPEN | Require measured product tradeoffs, especially movie lip-sync |
| Continuous deadline and render clock correction | EXPERIMENTAL | Bounded feedback and fractional resampling pass simulated-clock tests; device quality remains unverified |

RelayCore owns strict media envelope parsing, bounded reassembly and deterministic
deadline/reordering policy. It owns no sockets, AVAudioEngine or permission APIs.
RelaySecurity owns platform network-security configuration, random media keys and
the bounded DTLS sender/receiver. Its receiver composes RelayCore's pure policies.
macOS owns system capture and paced, bounded media submission. iOS owns the audio
session, deadline-driven playout and hardware clock. UI state remains on MainActor;
media processing must have explicit queue ownership and bounded handoffs.

## Implemented media contract (protocol v5)

The RLYD v1 envelope contains stream UUID, UInt32 audio sequence and fragment
index/count. Each sequence represents 10 ms of negotiated PCM. A 3,840-byte stereo
packet uses four fragments, each with 960 PCM bytes and a 32-byte header. This
keeps application datagrams at 992 bytes, below the provisional 1,152-byte ceiling.
See [the parser and deadline contract](../testing/media-deadlines.md).

Authenticate before parsing. Reject wrong streams, invalid lengths, inconsistent
fragment counts, duplicates and stale data. Reassembly storage must be bounded
both by count and age. A missing fragment expires that audio packet; it must not
hold later audio indefinitely. The receiver schedules by audio sample position,
not by comparing unsynchronized device wall clocks.

Each stream generates a fresh CryptoKit 256-bit symmetric key. The earlier KDF
proposal is superseded: a random key sent only inside the existing authenticated
TLS connection is simpler and avoids a custom derivation protocol. The offer
includes the UDP port and key; its request UUID is the media stream UUID. The
iPhone uses the authenticated control connection's remote host, not an arbitrary
host supplied in JSON. Neither keys nor control payloads are logged or reported.
This PSK design does not claim forward secrecy or secure erasure of Swift Data.

Both endpoints complete DTLS authentication before the iPhone acknowledges the
format and the Mac starts muted capture. One peer may handshake per listener,
with an eight-second readiness timeout. Disconnect/stop destroys the association,
discards queued media and restores Mac output. A new stream uses a new key and UUID.
The envelope version remains separate from the new control version 5; both apps
must be updated together. TCP remains available for the existing diagnostic
fixtures and microphone proof of concept.

The sender now admits up to 12 audio packets total (pending plus submitted), with
at most four submitted packets / 16 datagrams. Pending packets drain as sends
complete, rather than dropping the rest of a capture batch. At capacity it evicts
the oldest unsent packet; pending work expires after 80 ms before submission.
One queued ingress drain bounds dispatch work. Drops remain recorded instead of
stopping sharing. These limits are **PROVISIONAL**, not an end-to-end latency
guarantee; see the [batch regression and queue contract](../testing/media-sender-batches.md). The
receiver now keeps at most 64 partial packets for 340 ms and starts with an
80 ms deadline allowance that can grow to 300 ms, with a 64-packet reorder
window. See [adaptive network playout](adaptive-network-playout.md) for the
December 8 policy, evidence and latency tradeoffs. Each missing deadline produces
10 ms of silence. Late audio is discarded. Live playback now uses a separate
[render-driven ring](render-driven-playback.md), with a four-packet base target
plus 32 interpolation-lookahead frames, raised to cover the rounded actual render
quantum plus three packets and lookahead. Its logical storage cap is 24 packets;
that cap is not an intentional startup delay. The largest per-stream target is
retained until stop. See [clock discipline](clock-discipline.md) for the startup
burst and drift headroom calculation. These are
software buffer settings, not a measured end-to-end latency claim.

Quality under loss remains experimental. A large forward sequence jump reanchors
playout. A bounded [capture-pause recovery policy](../testing/capture-pause-recovery.md)
also reanchors after sustained starvation and observed forward progress without
replaying already played audio. Its device validation and continuous clock-drift
compensation remain release gates. Continuous correction now has an
[experimental implementation and simulated-clock tests](clock-discipline.md);
the live render ring uses a 24-packet capacity with interpolation lookahead.
Report expired, concealed, late and rendered audio
separately. Silence concealment preserves time but cannot restore lost sound.

## Small commit sequence

1. Record failed TCP experiment and this decision contract. Restore best-effort
   scheduling because the priority experiment did not establish an improvement.
2. Prove encrypted datagrams locally: matching and wrong keys, message boundaries
   and payload integrity. Keep the application path unchanged.
3. Implement the media envelope and bounded reassembly with deterministic tests
   for malformed packets, reorder, duplication, missing fragments and stale streams.
4. Implement deadline-based jitter/loss policy with a fake clock. Test missing
   audio, late bursts, stop/restart and long simulated clock drift independently.
5. Integrate negotiation, fresh keys and bounded socket ownership in small Mac
   and iPhone commits. Validate teardown and failure recovery before device tests.
6. Compare actual-device reports and audible playback against the saved TCP run.
   Extend duration and test interruption/reconnect only after the basic run passes.

Do not call the system production ready or ask for repeated listening checks while
only the transport foundation is implemented. The next useful device run needs
the complete bounded media path, rather than another unmeasured buffer increase.

References:
- [Apple DTLS/UDP parameters](https://developer.apple.com/documentation/network/nwparameters/init(dtls:udp:))
- [Apple TCP data transfer report](https://developer.apple.com/documentation/network/nwconnection/datatransferreport/pathreport)
- [Apple PSK limitations, including QUIC](https://developer.apple.com/documentation/technotes/tn3213-moving-from-multipeer-connectivity-to-network-framework)
