# Listening timing investigation

## Verified observations, 2026-11-11

The user tested Mac build `ada5d80` with the installed iPhone build on the same
Wi-Fi router. They confirmed all three routing behaviors: audio reaches the
iPhone, captured Mac output is silent during sharing, and local sound returns
after stopping. A run lasted over 30 seconds but broke up heavily and eventually
stopped with the local send queue full. This is a routing milestone, not a stable
playback or production-readiness result.

The iPhone report with run ID `3E714C08-DD92-4D5E-9473-B7452D6A83F1`, started at
2026-11-11T13:51:27Z, covers a 137.24-second connection session with multiple
sharing attempts. Do not treat that duration as continuous audio duration.

| Measurement | Observed value |
| --- | ---: |
| Received audio packets | 8,723 |
| Audio payload bytes | 33,496,320 |
| Decode / scheduling failures | 0 / 0 |
| Missing audio sequences | 0 |
| Playback underruns | 155 |
| Dropped playback chunks | 2,275 |
| Dropped playback frames | 1,092,000 |
| Maximum inter-packet arrival gap | 418.64 ms |
| Playback maximum occupancy/target | 5,760 frames = 120 ms |
| Maximum control RTT | 509.11 ms |

Mac logs show send queue exhaustion with 20 pending packets and four submitted
operations. Maximum local completion durations across three failed sessions were
214.71 ms, 197.67 ms and 68.48 ms. These callbacks include local queue scheduling;
they are not measurements of network transit time. No capture batch larger than
12 packets was logged in the inspected interval.

## Interpretation and next experiment

Continuous application sequence numbers and zero decode failures point away from
invalid protocol data. The playback queue demonstrably discards valid audio when
bursts exceed its bound. Receive gaps exceed the playback buffer's entire budget.
We have not yet separated source cadence, conversion delay, MainActor scheduling,
transport delivery, and receiver processing. Being on one router does not settle
which of these caused the gaps.

Keep queue sizes and wire format fixed while instrumenting those boundaries.
Use monotonic durations within each endpoint; do not subtract timestamps from
different devices. Compare capture callback gaps, capture-to-conversion delay,
conversion time, handoff delay, local send completions and receive processing.
Only then choose whether to change queue ownership, pacing, transport, or the
latency policy. A larger buffer might reduce starvation while worsening movie
lip-sync; it is not a substitute for finding the delay.

The original iPhone-to-Mac proof of concept remains achieved. The current product
direction is Mac audio on iPhone with wireless-headphone routing.

## Diagnostic build, 2026-11-12

The optional `snapshot.counters.pipelineTimings` object adds these endpoint-local
durations to schema-v1 JSON. Existing reports without it still decode. Each stage
stores sample count, total and maximum nanoseconds, plus nine fixed histogram bins
with inclusive upper bounds of 1, 5, 10, 20, 50, 100, 250 and 500 ms; the last bin
is above 500 ms. The histogram supports approximate distribution comparisons,
not exact percentiles or raw trace reconstruction. Memory does not grow with run
duration. These diagnostic fields do not change the wire protocol.

| Stage | Owner and precise boundary |
| --- | --- |
| `captureCallbackInterval` | Mac worker: interval between timestamps of successfully copied HAL callbacks; reset between source instances |
| `captureToConversion` | Mac: callback timestamp before copy to worker dequeue; includes copy, ring waiting and a blocked main handoff |
| `conversion` | Mac worker: one AVAudioConverter call, excluding metric collection |
| `packetization` | Mac worker: PCM frameization and packet-array append |
| `captureHandoff` | Mac: dispatch of a completed batch to start of its MainActor closure |
| `audioSendCompletion` | Mac: immediately before socket send to current-connection completion callback, successful or failed; includes callback scheduling |
| `receiveProcessing` | iPhone: one received byte chunk's decode and playback-enqueue work, including any control handling in that chunk |

The HAL callback records only a monotonic timestamp alongside the existing
preallocated audio slot. Release/acquire publication protects both the timestamp
and audio; the worker reads them before releasing that slot back to the callback.
Histogram collection takes place on the worker or transport queue, never inside
the HAL or render callback. Mac disconnect writes timing summaries to OSLog and
the existing report. It logs no PCM data, pairing codes or media titles.

### Next run

1. Install the diagnostic builds and connect on the same router.
2. Play the same local clip for 30–60 seconds, keeping the setup comparable.
3. If sharing stops automatically, preserve that run. Otherwise disconnect once
   after listening so both endpoint reports and the Mac timing summary are saved.
4. Compare the new stage distributions with playback arrival gaps and underruns.
   A large capture callback interval implicates the capture cadence; a large ring
   wait with regular callbacks implicates conversion/handoff; a large handoff
   delay implicates main-queue scheduling. Small local stages with large receive
   gaps narrow the investigation toward delivery or receiver scheduling. None of
   these alone proves radio loss or one-way latency.

Validation: 74 core tests, two TLS handshake tests and four security tests passed;
Mac capture tests passed. Histogram boundary tests, report round-trip, old-report
compatibility, per-run reset and overflow-safe totals cover the measurement code.
The signed Mac test build and signed physical-iPhone build passed. Xcode refreshed
the iPhone development provisioning profile before the latter build succeeded.
Queue capacity, playback target policy and PCM format are unchanged for comparison.

## Diagnostic result and network scheduling experiment

The 02:37 run on 2026-11-12 used the new measurements. Mac maxima were:

| Stage | Maximum |
| --- | ---: |
| Capture callback interval | 10.923 ms |
| Capture-to-conversion wait | 5.925 ms |
| Conversion | 0.375 ms |
| Packetization | 1.397 ms |
| MainActor handoff | 0.095 ms |
| Completed audio send | 170.094 ms |

The iPhone report `E5B86428-8C27-43CF-92D1-DA5EF5C57CFD` recorded 1,558 audio
packets, 591 dropped chunks, 34 underruns and a maximum arrival gap of 897.20 ms.
Decoding, scheduling and sequence-gap error counts were zero. The largest
receive-processing sample was 277.72 ms, but this measurement includes control
messages and engine startup. It must not be presented as an audio-only cost.
A second short run again showed regular capture but a send-queue failure.

This evidence localizes the observed large delays downstream of capture and the
Mac handoff. It does not distinguish radio scheduling, TCP retransmission, receiver
scheduling, or the interaction of these. The slowest outstanding sends are still
unfinished when the queue fills, so completed-send maxima omit those operations.

**EXPERIMENTAL:** request `NWParameters.ServiceClass.interactiveVoice` for Relay's
live audio connection, matching its latency-sensitive remote-speaker requirement.
Previously the connection used the default best-effort service class. This is an
OS/network scheduling hint; its effect depends on the network. It does not turn
TCP into a real-time protocol, reserve bandwidth or remove head-of-line blocking.
The authenticated TCP stream, PCM format and both queue capacities stay fixed.
Both endpoints record `networkServiceClass` in their JSON context for comparison.

The Mac also starts a Network.framework transfer report when the connection is
ready and collects it once on disconnect. OSLog records per-path sent/retransmitted
transport bytes, received duplicates/out-of-order bytes and TCP RTT, tagged with
the old metrics run and peer-session IDs. An asynchronous report cannot update a
later connection's counters. This diagnostic is in the Mac log, not embedded in
the synchronous endpoint JSON. TCP retransmissions are distinct from unobservable
Wi-Fi link-layer retries and from Relay sequence discontinuities.

The iPhone adds `audioPlaybackEnqueue`: sequence/payload validation and synchronous
playback enqueue for one audio packet. It excludes format negotiation and engine
startup, allowing comparison with the broader `receiveProcessing` measurement.

Repeat the same local clip on the same router. Assess audible continuity, dropped
frames, underruns, send timing and the new TCP report. If the scheduling request
does not improve those results, do not describe it as a fix or increase buffers
without revisiting the latency/transport contract.

Validation for this experiment: all 80 package tests (including real TLS
handshakes) passed, and both signed Mac and physical-iPhone builds passed.
Improvement in real-device listening is still pending the comparison run.

### Comparison outcome: priority experiment failed

The same-router run at 02:46 on 2026-11-12 still exhausted the send queue. The
iPhone report confirms `networkServiceClass: interactiveVoice`, so the intended
setting was present. TCP reported 14,032 retransmitted transport bytes, 1,681,114
sent transport bytes, 59 ms smoothed RTT and 25 ms minimum RTT over 13.326 seconds.
The iPhone received 449 audio packets, dropped 128 playback chunks and recorded
12 underruns; its maximum arrival gap was 234.63 ms. Audio-only enqueue peaked at
21.27 ms (659.12 ms total across 449 packets), excluding engine startup.

This failed the requested listening outcome. The service-class override is removed;
timing and TCP diagnostics remain. The next work is the staged
[media transport revision](../architecture/audio-datagram-plan.md), beginning with
a separately tested encrypted datagram foundation. No claim that DTLS alone fixes
playback follows from this evidence.

References:
- [Network service class](https://developer.apple.com/documentation/network/nwparameters/serviceclass-swift.property)
- [TCP path report](https://developer.apple.com/documentation/network/nwconnection/datatransferreport/pathreport)
