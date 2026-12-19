# Isolating residual playback gaps

The [previous device runs](adaptive-network-playout.md) mix startup, pauses and
steady playback. Four additional saved iPhone reports from the
`background-control-resume-20261209` build included two snapshots with no
rendered audio. The two carrying audio used 48 kHz stereo Float32.

| Run prefix | Concealed packets | Expired partials | Late packets | Intentionally paused packets | Renderer underruns |
| --- | ---: | ---: | ---: | ---: | ---: |
| 6D7A3D9C | 792 | 396 | 222 | 2,354 | 15 |
| E873227E | 213 | 228 | 33 | 9,528 | 5 |

Neither report identifies Wi-Fi band. Both lack IP receive timestamps. Their
largest complete-packet callback gaps (910 ms and 638 ms) include periods in
which playback was disabled. Do not assign those extremes to active listening,
infer RF loss or sum overlapping counters. Partial expiration includes capacity
eviction. Only data still present at the deadline can help that deadline.

## Additional JSON context

All fields below cover one receiver instance across pauses. A new sharing
request creates a fresh instance. Existing run counters can span multiple
receivers. Read a Stop Sharing snapshot for each attempt.

| Field | Meaning |
| --- | --- |
| `activePlayoutIntervals` | Count of enabled intervals with a first complete packet. |
| `activeMaxCompletePacketGapNanoseconds` | Largest local callback interval between complete packets within one enabled interval. Zero if no pair was observed. Includes receiver scheduling. |
| `deadlinePeakTargetMilliseconds` | Highest deadline allowance in this stream, retained after pause. Starts at 80. |
| `streamPlayoutPackets`, `streamConcealedPackets` | All emitted deadlines and the subset missing complete PCM. Excludes skipped deadlines. |
| `postWarmupPlayoutPackets`, `postWarmupConcealedPackets` | Same measurements at least one second after the first complete packet of each enabled interval. |
| `postWarmupConcealedAtMaxTarget` | Subset of post-warmup misses while the configured allowance was at its maximum. |

One second matches the deterministic warmup comparison. It is a reporting
boundary only. A receiver resynchronization during uninterrupted sharing
does not restart warmup. That prevents recurring gaps from disappearing
from the post-warmup results.

The subsequent [partial PCM policy](../architecture/partial-pcm-playout.md)
reports the subset of misses with surviving fragments. For that build compare
whole silent substitutions separately from partially concealed packets.

## Repeatable physical comparison

Use the same local movie clip, positions, router and volume. Record the band
manually for both endpoints. Start a fresh connection per run. Share for
two minutes, one minute awake and one with the iPhone screen off. Avoid
pauses. Stop sharing to save the report. Repeat on 5 GHz. Separate interrupted
runs. Compare post-warmup misses per emitted packet, peak target, active
arrival gap, skipped deadlines and renderer underruns. Note perceived breaks
and lip-sync independently. Do not raise the 300 ms allowance solely because
a report includes long callback gaps.

## Physical result — 2026-12-19, partial PCM

**Audible breakup decreased substantially. Dialogue lagged the picture.**
The listener could not tell when the delay started. This run does not meet
movie playback acceptance.

Tested build `partial-pcm-playout-v1` at `dab00b4` on iPhone 13 with 48 kHz
stereo. The Mac was on 2.4 GHz, channel 1, 20 MHz width. Three signal checks
ranged from −79 to −74 dBm. The report does not identify the iPhone's radio
band. The run included one active playback interval and ended paused. There
are no reliable screen-state boundaries or direct audio/video offset samples.

| Observation | Result from iPhone run `1E5443FF…` |
| --- | ---: |
| Emitted deadlines, including warmup | 17,674 |
| Deadlines without complete PCM | 617 |
| Partial packets with surviving PCM | 90 |
| Original frames retained across those packets | 26,040 (542.5 ms in total) |
| Whole silent substitutions | 527 |
| Post-warmup whole substitutions | (560 − 87) / 17,606 = 2.69% |
| Post-warmup misses at maximum target | 560 of 560 |
| Active maximum complete packet callback gap | 1,305.72 ms |
| Renderer underruns / overflow chunks | 12 / 1 |
| Resynchronizations | 13 |

The 542.5 ms is preserved source material spread across the stream. It does
not quantify audible improvement or latency. Consecutive missed deadlines
can form one audible break. The session ended with control connection
error 53 while the phone was inactive and playback was user-paused.
Exclude that from the active audio diagnosis. No IP receive timestamps
were available. The Mac sender log showed a maximum capture callback interval
of 10.92 ms across 17,501 intervals. This does not isolate radio delay from
later sender scheduling or receiver stalls.

### Why sync needs a separate test

The deadline allowance rose from 80 to 300 ms in three steps. The final
80 ms snapshot followed a pause reset. Separately, the renderer saw a
4,096-frame request and raised its priming target to 5,792 frames (120.7 ms).
The ring holds its largest target for the engine lifetime. The sampled mean
queue occupancy was 4,376,846 frames / 699 observations / 48 frames per ms
= 130.45 ms. Samples are taken on enqueue and at lifecycle boundaries.
These figures cannot be added to infer the audio/video offset.

For the next test, keep the build fixed. Use a local clip with a visible
flash and synchronized click. Record screen and phone sound with one
external recording device to compare offset at startup and after bursts.
Compare the same positions and clip on 5 GHz separately. Before lowering
buffer limits, measure how long large render requests persist and test
whether smaller targets after recovery cause renewed underruns.
