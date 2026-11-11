# Live audio delivery: transport revision

Status: **PROVISIONAL direction**, with an **EXPERIMENTAL** DTLS implementation.
This is a staged migration plan, not a description of the current shipping path.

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
| Bind a fresh media key and media connection to one negotiated stream | PROVISIONAL | Specify key derivation, fresh salt, stream identity and teardown before integration |
| Keep Float32 PCM initially for comparison | PROVISIONAL | Isolate transport behavior before codec changes; bandwidth is still approximately 3.07 Mbit/s for stereo at 48 kHz |
| Datagram application payload ceiling of 1,152 bytes | PROVISIONAL | Leaves space for UDP/IP and DTLS framing; validate real paths and IPv6 |
| Render by a sample timeline; expire late audio and conceal gaps | LOCKED behavior | Datagram delivery alone does not provide usable playback |
| Codec, target latency, drift correction and quality thresholds | OPEN | Require measured product tradeoffs, especially movie lip-sync |

RelayCore owns strict media envelope parsing, bounded reassembly and deterministic
deadline/reordering policy. It owns no sockets, AVAudioEngine or permission APIs.
RelaySecurity owns platform network-security configuration and media-key derivation.
macOS owns system capture and paced, bounded media submission. iOS owns the audio
session, deadline-driven playout and hardware clock. UI state remains on MainActor;
media processing must have explicit queue ownership and bounded handoffs.

## Required media contract before connecting apps

Define a versioned datagram envelope containing stream identity, audio packet
sequence/sample position and fragment index/count. A 3,840-byte stereo 10 ms PCM
packet cannot fit in one small datagram. Fragment it at the application boundary
or negotiate a smaller audio quantum; do not depend on IP fragmentation.

Authenticate before parsing. Reject wrong streams, invalid lengths, inconsistent
fragment counts, duplicates and stale data. Reassembly storage must be bounded
both by count and age. A missing fragment expires that audio packet; it must not
hold later audio indefinitely. The receiver schedules by audio sample position,
not by comparing unsynchronized device wall clocks.

Specify a fresh media key derived with a standard KDF from the paired secret and
fresh negotiated session/stream context over the existing authenticated channel.
Never log that key. Authenticate the datagram association and confirm receiver
readiness before muting/capturing. On disconnect, destroy the association, erase
its pending state and restore Mac output. Limit concurrent handshakes and timeouts.
The current transport probe does not yet implement this session binding.

Loss handling must output the expected number of frames and advance the timeline.
Initial bounded silence/fade concealment can establish correctness; quality under
loss remains experimental. Recover to fresh audio after an outage instead of
replaying accumulated old samples. Report expired, missing, concealed and rendered
frames separately. Clock drift remains a release gate even on a loss-free network.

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
