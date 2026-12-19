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
