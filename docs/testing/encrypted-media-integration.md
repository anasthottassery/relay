# Encrypted media integration and verification

## Why this change exists

The live TCP send queue repeatedly filled while the iPhone received audio in
bursts. The evidence supports a delivery-timing problem, not a claim that the ISP
plan is too slow. Local playback depends on the LAN and both applications.
Moving live audio to DTLS avoids TCP's ordered retransmission delay; it does not
guarantee loss-free radio delivery or automatically fix audio-device scheduling.

The protocol v5 control connection retains TLS pairing, negotiation, start/stop
and RTT. A fresh random stream key and UDP port travel only in that connection.
The RLYD envelope, reassembly and deadline policy remain testable without sockets
in RelayCore. RelaySecurity owns the actual encrypted sockets and serial queues.

## Ownership and backpressure

Sender callbacks run on `relay.media.send`; receiver callbacks and its deadline
timer run on `relay.media.receive`. `stop()` must be called from outside those
queues, synchronously quiesces them, and is idempotent. Platform failure callbacks
dispatch to MainActor before teardown. One sender handoff and 16 in-flight
datagrams bound submitted work. Overflow discards and counts audio; it never waits
on a network operation from a hardware audio callback.

The phone delivers deadline output directly to its serial audio player. UI state
and negotiation stay on MainActor. Real packet arrival intervals are measured at
reassembly, not at the regular timer output; synthesized silence must not make
network jitter appear better. Playback render completion remains a software
observation, not a microphone measurement of audible output.

## Metrics contract additions

`mediaEvents` is optional in schema-v1 reports for compatibility with older files.
Counters reset with the endpoint run and are saturating, lock-protected counts:

| Counter | Boundary |
| --- | --- |
| datagramsReceived | Decrypted complete DTLS messages delivered to the receiver |
| invalidDatagrams | Rejected envelope, stream UUID or negotiated payload size |
| expiredReassemblies | Partial packets evicted by age or capacity |
| latePackets | Fully reassembled audio behind the current playout sequence |
| duplicatePackets | Fully reassembled duplicate already in the reorder buffer |
| concealedPackets | Missing deadlines emitted as silence |
| resynchronizations | Forward sequence jump beyond the reorder window |
| skippedDeadlines | Expired intervals skipped after a stalled receiver worker |
| senderDroppedPackets | Packets refused by the bounded sender handoff/submission limit |

Partial duplicate fragments are ignored, not counted as complete duplicate packets.
Received audio packet counters count real reassembled audio, including late packets;
they exclude synthesized silence. Sent audio packet counters count successful
local completion of all fragments, not proof of delivery to the phone. Failed or
cancelled partial sends are not counted as completed audio. Byte counters include
application headers and payload, excluding TLS/DTLS/IP overhead. Reports identify
the media transport so TCP baseline byte totals are not compared blindly.

## Automated evidence and remaining gate

`RelayDatagramMediaTests` uses the actual sender/receiver on loopback with a fresh
key. It verifies exact stereo PCM integrity, out-of-order sequence scheduling,
silence on a missing packet, 12 fragment receipts, teardown and offer encoding.
DTLS tests separately reject wrong keys. Fake-clock tests cover parser failures,
fragment expiry, bounded storage, wraparound and deadline behavior. Loopback
timeouts are test-harness safeguards, not product latency targets.

Build both platform apps and run Mac capture tests before installing matching
builds. Then listen to the same clip for 60 seconds on the same router, stop sharing
and disconnect to save reports. Check Mac suppression/restoration, phone dropouts,
sender drops, late packets, concealment, underruns and format failures. Compare
with the saved TCP baseline; follow with longer and interruption tests only after
the basic run passes. Cross-device audio quality and drift are not proven by the
local tests.

## 2026-11-12 implementation check

- Shared package: 80 RelayCore XCTest cases, seven transport XCTest cases and
  four Swift Testing security cases passed (91 total).
- Mac capture regression: three tests passed, including a parameterized test
  with two cases (four executions); no reported runtime warnings.
- Signed RelayMac and device-targeted RelayIOS builds succeeded.
- The matching iPhone build was installed. Physical listening results remain
  pending; installation and loopback integrity do not establish audio quality.

The platform integration waits for both DTLS readiness and format acceptance
before starting Mac capture. Stream stop, failure and disconnect tear down the
media association; the phone quiesces media/playback before its final metrics
snapshot. The established iPhone-to-Mac proof of concept and TCP fixture path
remain available as diagnostics.
