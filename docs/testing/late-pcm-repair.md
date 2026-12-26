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

## Keeping the same audio timeline

The deadline and the first use of a sample are different events. Suppose
sequence 40 misses its deadline. The producer writes the usual 480-frame fallback
and saves its absolute position. If sequence 40 completes a few milliseconds
later, the producer can send a copy to the render thread. The render thread
alone can replace the slot in place. Inserting a second packet at the end would
instead move every later sound by 10 ms.

The producer remembers at most 24 missing positions. Four preallocated slots
hold repair attempts, at most 15 KiB of PCM in stereo. The producer publishes
each copy with a release store. The consumer takes one acquire snapshot per
callback and drains at most four copies. It releases those slots back to the
producer. No waiting, allocation, dispatch or network work occurs in the
callback. Neither ring cursor nor clock correction changes on repair.

The consumer rejects a destination behind its read position, including after
a discard. It also protects 32 frames of interpolation lookahead. A partially
read packet stays as it was. A full repair queue drops work. A late packet
cannot replace a successful original, claim a different partial grant or
insert more audio. The continuity preset allocates no repair queue.

## Deterministic checks

Run `swift test --package-path RelayCore --filter RelayLatePCMTests`. At 48 kHz,
a 5 ms render callback and a fixed 100 ms network target, compare the same
deadlines with and without repairs. The reference uses the original packets
except where the renderer already touched a missing slot.

| Simulated delivery over four seconds | Whole misses | Restored before use | Unrepaired |
| --- | ---: | ---: | ---: |
| Eight 110 ms holds | 8 | 8 | 0 |
| Alternating 110 and 120 ms holds | 12 | 8 | 4 |

The tests compare every output sample to the reference. They compare startup
priming, queue occupancy and consumed frames against the original pipeline.
These deliberately timed holds demonstrate the available window. Longer stalls,
lost packets and audio already sent to hardware remain outside it. Use
`swift test --package-path RelayCore --sanitize=thread --filter RelayLatePCMTests.testConcurrent`
for the concurrent stereo check.
