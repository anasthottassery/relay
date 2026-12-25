# Playback priority for Mac video

## Evidence and scope

The listener reported a roughly constant delay from the start on the iPhone
speaker. Two iPhone 13 reports from `lip-sync-recovery-v1` confirm V2 grants.
Neither report measures the screen or speaker directly. The band for these
runs is unverified.

| Metric | D4C38A0C | 5FC3DE21 |
| --- | ---: | ---: |
| Initial / peak / final network target (ms) | 80 / 230 / 80 | 80 / 270 / 170 |
| Hardware callback (ms) | 21.33 | 21.33 |
| Render target at 48 kHz (frames) | 2,912 | 2,912 |
| Sampled mean queue occupancy (ms) | 58.91 | 52.05 |
| Playback underruns | 10 | 20 |
| Backlog recoveries | 8 | 15 |
| Catch-up packets reported | 0 | 0 |

The previous work addressed stale queues and slow recovery. Even a perfect
link started with an 80 ms receiver deadline followed by a separate renderer
that wanted about 61 ms of audio. The user could perceive a delay before
any congestion. Adding buffer targets cannot measure the actual sound offset.

## Decision

The iPhone snapshots a local preference when accepting a stream. **Video sync**
is the new default for peers using the existing V2 grant protocol. **Fewer
gaps** retains the previous adaptive allowance. Legacy V1 always retains the
older policy. The setting changes the next sharing session. A pause, resume
or automatic backlog reset preserves the selected policy and cannot itself
initiate sharing. The sender, wire format and tap are unchanged.

| Policy | Initial network allowance | Maximum adaptive target |
| --- | ---: | ---: |
| Video sync | 30 ms | 100 ms |
| Fewer gaps | 80 ms | 300 ms |

These are experimental scheduling budgets. Late packets can be lost when
the link needs more headroom. The cap cannot bound earlier network queues.
`playbackPriority` reports the actual choice. `assemblyToPlayout` measures
iPhone uptime between full reassembly and accepted V2 PCM handoff. It excludes
fragment arrival spread, partial PCM, dropped packets, rendering and output.
It avoids subtracting the averages of two differently sampled grant histograms.

## Compare using the same inputs

Run `swift test --package-path RelayCore --filter 'RelayVideoPlaybackTests|RelayPlayoutAgeTests|RelayDatagramMediaTests'`.
The [paced FIFO experiment](../testing/media-recovery.md) includes overload
from second 3 to 18 in 30 seconds. The new profile gives up additional audio
during overload. Both deliver all 1,001 ending slots from second 20 onward.

| Receiver output measurement | Video sync | Fewer gaps |
| --- | ---: | ---: |
| Healthy age | 30 ms | 80 ms |
| Age at end of impaired run | 40 ms | 90 ms |
| Worst PCM age during impaired run | 355 ms | 330 ms |
| Completed outputs in impaired run | 1,749 | 1,835 |
| Longest gap | 1,335 ms | 1,460 ms |

The [speaker onset test](../testing/speaker-onset.md) extends this comparison
through the iPhone renderer and documents the video-specific I/O request.

Use the [local reference clip](../testing/lip-sync-fixture.md) and compare both
modes under the same conditions. Record the first offset separately from the
offset after a burst. Do not accept low latency if achieved by long silence.
