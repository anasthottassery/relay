# Late PCM and video sync

## What the phone measured before repair

Three iPhone 13 runs on `speaker-onset-v1` used Video sync, 48 kHz stereo and a
5 ms I/O buffer. The route sample was Headphones. The Mac was on 2.4 GHz before
testing. Neither report nor listening feedback establishes both radios' bands
throughout playback. The listener reported good sync with occasional gaps.

| Run prefix | Post-warmup outputs | Whole misses | Partial misses | Render underruns |
| --- | ---: | ---: | ---: | ---: |
| 926D6E99 | 14,087 | 226 | 109 | 3 |
| 8330C09F | 6,598 | 342 | 29 | 20 |
| 0A1539EF | 9,385 | 389 | 63 | 11 |

There were 957 whole misses in 30,070 outputs (3.18%). In the last run 381
complete packets arrived late. We cannot tell from those counters how many
could still have reached the audio hardware in time. Keep both packet deadlines
and render priming fixed when testing changes.

## Reading a burst

A whole miss means zero original frames at a 10 ms network deadline. Subtract
`postWarmupPartialPlayoutPackets` from `postWarmupConcealedPackets` to count
whole slots. Group consecutive whole slots with `postWarmupWholeRuns1`,
`postWarmupWholeRuns2`, `postWarmupWholeRuns3To5` and `postWarmupWholeRuns6Plus`.
These count runs. For example, three adjacent whole misses add one to the third
bucket. A partial or complete packet, skipped sequence, pause or timeline reset
ends a run. The current run is included even in a mid-stream snapshot.
The first second after the first complete arrival of each active interval is
excluded. A render underrun is separate and may overlap a network gap.

Run `swift test --package-path RelayCore --filter RelayPlayoutDiagnosticsTests`
to check snapshot, warmup, wraparound and run boundaries.
