# Comparing two Video sync receivers

**Question.** Does the iPhone handoff change leave more audio missing under
the same conditions? Keep the [existing timing policy](iphone-playback-handoff.md)
fixed throughout. A fast enqueue alone cannot answer this question.

| Label | Receiver commit | Report implementation |
| --- | --- | --- |
| A | `9c389a1` | `late-pcm-repair-v1` |
| B | `d4f0af7` | `playback-handoff-v1` |

## Evidence before the comparison

The two earlier user runs on 2.4 GHz had 496 of 33,952 (1.46%) and 547 of
15,331 (3.57%) whole slots still missing after repair, respectively. Both used
headphones. The longest measured enqueue fell from 103.43 to 3.18 ms. The
runs differed in duration and were hours apart. Neither isolates the build
effect. Both apps can stay responsive while many packets miss their deadlines.

## Keep the sender comparable

The [compact delivery experiment](low-latency-delivery.md) allows two
wire formats with the same decoded Float32 stereo output. The receiver
scorer accepts four `s16le` runs or four `f32le` runs. A report predating
`mediaWirePCM` used Float32. Mixed or unknown encodings fail validation.
Keep the same Mac launch options throughout. The iPhone's service class
cannot verify the Mac's outgoing scheduling request. Record the Mac
`Media scheduling` entry for each stream when using Debug builds.

## Controlled input on the Mac

Run from the repository root with the Swift toolchain on macOS 15 or later.

```sh
bash scripts/compare-playout-revisions.sh 9c389a1 d4f0af7
```

The script reads the relevant Swift files at each ancestor commit into a
unique ignored build directory. It compiles them separately with the same
harness, without a checkout. Each run feeds 6,000 stereo Float32 packets at
48 kHz into the receiver, using a virtual 5 ms render tick and 10 ms packets.
The clock stops at 60 seconds without flushing the tail. The comparison covers
every rendered sample in both channels, render counts, consumed and queued
frames, the network target at each tick, and the printed totals. A difference
returns a nonzero exit status. The printed directory contains both results.

| Schedule | Slots emitted | Initially empty | Partial | Whole repairs | Underruns |
| --- | ---: | ---: | ---: | ---: | ---: |
| Regular | 5,997 | 0 | 0 | 0 | 0 |
| Grouped arrivals | 5,990 | 287 | 0 | 62 | 1 |
| Grouped with fragment omissions | 5,990 | 267 | 79 | 50 | 1 |

Both revisions produced identical digests in all three schedules. Each first
supplied frames at 50 ms on this virtual clock. Neither overflowed. Grouped
delivery holds packets starting 200 ms into each second for 110, 120, 170,
230, 105 and 135 ms in rotation. The third schedule also removes fragment
index 2 from sequences 17, 90, 163 and so on. A partly recovered slot and
an empty slot are separate outcomes. Compare both.

The harness starts with inputs assumed fresh. It exercises packet splitting,
reassembly, deadlines, repair and rendering. It skips the radio, socket,
grant exchange, concurrent iOS queues, audio session and output hardware.
Identical samples here constrain the search to differences outside these
tested paths or schedules. **50 ms is not a lip-sync measurement.**

## Physical comparison

The [first four-trial result](video-sync-24ghz-20261227.md) includes the
measurements, exclusions and limits of the comparison. To repeat it, follow
these steps.

1. Keep the same Mac app (`speaker-onset-v1`), iPhone, headphones, volume,
   source player, local dialogue clip and start time. Keep positions fixed.
   Check both devices are on 2.4 GHz before each trial. Record the Mac
   channel and signal level, power mode, screen state and any interference.
2. Run **B, A, A, B**. This puts each version first in one adjacent pair,
   balances a linear time trend and leaves the current version installed.
   Use a new connection for every trial, including the two A runs.
3. Select Video sync. Keep Relay foregrounded with the display awake during
   this first comparison. Share the same 60 seconds without pausing. Check
   speech against the picture near the start and end. Note audible breaks
   separately. Stop Sharing before disconnecting. Collect one iPhone report
   and the matching Mac session summary per run. Keep raw data local.
4. Retain failed trials and label them. Repeat an interrupted pair under
   matching conditions. Check identifiers, output route, sample format,
   observed I/O duration, 1,440-frame prime and 30–100 ms policy. Keep the
   screen-off experiment separate. Verify any suspected sync regression
   with the [flash and click fixture](lip-sync-fixture.md).
5. Compare **B minus A** within each pair. Use remaining whole slots per
   10,000 scheduled slots as the primary measure. Also inspect remaining
   partial slots, renderer underruns, pre-repair runs of at least six whole
   misses per 10,000 post-warmup slots, and recoveries. See
   [counting boundaries](late-pcm-repair.md). An underrun is a shortage in
   the render ring. The ring can stay full of concealing samples during a gap.

Two pairs are a first check. Disagreement between pairs warrants repetition.
A reproducible rise in missing audio or a lip-sync regression warrants
investigation before release. Avoid spending more latency to hide either.

## Score the reports

Use the iPhone Stop Sharing exports in chronological order. Multiple exports
of one session can have different filenames. Check the run and session IDs.

```sh
swift run --package-path RelayCore relay-metrics-compare --video-baab B1.json A1.json A2.json B2.json
swift test --package-path RelayCore --filter VideoComparisonTests
```

The tool labels the outer build B and the inner build A. Check the printed
build IDs against the table above. It rejects repeated sessions, a changed
route or timing policy, mixed streams that disagree with run counters and
impossible repair totals. Inspect rejected reports and retain them with the
trial notes. A difference in startup priming can itself be a finding.

| Column | Numerator | Denominator |
| --- | --- | --- |
| Whole | Concealed − partial − repaired whole | All stream slots |
| Partial | Partial − repaired partial | All stream slots |
| Underruns | Times the renderer ran out of samples | All stream slots |
| Recoveries | Backlog recoveries | All stream slots |
| 6+ runs | Consecutive whole misses of length ≥ 6 at handoff, counted once per run | Slots after the first second of the active interval |

The tool scales each rate to 10,000 slots before subtracting unrounded
values within each pair. Positive means more events on B. It assumes both
builds instrument repairs, with sparse event counters omitted at zero.
Use the ordinary two-file mode for other versions. Reports cannot establish
that the clip, radio band, screen state, Mac build or duration matched.
Check those controls in the trial notes before interpreting the output.

Three unit tests check the arithmetic and rejection rules. As a format
check, synthetic copies of the earlier exports produced the expected whole
rates of 146.09 and 356.79, and burst rates of 8.56 and 24.28. Those copies
do not add observations to the physical experiment.
