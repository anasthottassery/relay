# Receiving bursts without adding playback delay

[The device comparison](#5-two-physical-runs-on-24-ghz) found that Relay
was already waiting for the next message through most of each long gap.
Both the Mac and iPhone saw bursts. The early
receive experiment remains off by default.

## 1. Separate a batch from normal fragmentation

In ordinary compact mode one 10 ms stereo packet becomes two datagrams.
Their callbacks can occur back to back even on a healthy path. Use
`relay-metrics-compare --media-timing` with the [matched Debug exports](packet-spacing.md).
Look for several **different** sequence numbers arriving together.

Start with a [matched long gap](packet-spacing.md#2-match-both-directions).
The destination spacing must exceed 100 ms while source spacing is at most
20 ms for audio or 60 ms for grants. Starting at the returning fragment,
include observations up to and including 5 ms later. Stop at the first
reset, ambiguous ID, missing match, skip or reversal on either endpoint.
Measure each span from first to last record on its own clock. A fragment
at the window edge can count without its partner. These are distinct IDs
observed, not necessarily complete packets.

| Saved 31 December 2026 trace | Mac audio → phone | Phone grants → Mac |
| --- | ---: | ---: |
| Qualifying gaps | 63 | 98 |
| At least two distinct IDs in the next 5 ms including the return | 60 | 84 |
| Of those, spread over more than 20 ms at the source | 40 | 84 |
| Largest source span → observed destination span | 46.229 → 4.590 ms | 225.810 → 2.239 ms |
| IDs in that example | 6 | 9 |

The iPhone was still running its 5 ms timer during the gaps. This shows
compression of packet spacing in both directions. Callback timestamps
alone cannot separate OS queues, radio delays and Relay's own receive
scheduling. No IP timestamps were available. The [original sample](packet-spacing.md#4-physical-run-on-24-ghz-31-december-2026)
was a bounded prefix within a session that included a pause.

The DTLS receiver asks for one message, processes it on its serial queue,
then requests the next. The Mac follows the same pattern for grants.
Two costs deserve separate tests. How long does the application wait to
ask again? Once it asks, how long before the next callback can run?
Faster processing after a burst begins cannot restore an elapsed deadline.

Run `swift test --package-path RelayCore --filter 'PacketSpacingTests|PacketReplayTests|MediaTimingComparisonTests'`.
All 12 tests passed, including same-packet halves, a 5 ms edge, a skipped
fragment and interval changes on either side.

## 2. Measure the receive loop on one socket

`video-receive-schedule-v1` leaves the Mac alone. In a Debug iPhone
build, time the start of a valid, active audio callback, the next call to
`receiveMessage` and the next callback entry on that same queue. Do not
bridge the first receive, a pause, reset, probe, invalid message or
intervening non-audio callback. Stop and error paths do not post another
receive. No change to timer frequency, queue priority or service class.

| Stream timing | Boundary |
| --- | --- |
| `callbackToRequest` | Previous callback entry to requesting the next message |
| `requestToCallback` | Just before that call to entry into its callback |
| `gapCallbackToRequest`, `gapRequestToCallback` | Same two components restricted to callback intervals strictly over 100 ms |

The two spans partition each sampled interval. Add totals only when counts
match. Do not add maxima. Time after the request can include processing of
the prior message, dispatch and DTLS work, an empty receive queue or the
network path. It is not a measurement of radio delay. The older
`fragmentGap` counter timestamps after validation, so it can differ near
the cutoff. Only this experiment's interval uses callback entry twice.

**EXPERIMENTAL.** Launch the Debug iPhone app once with
`--relay-test-early-receive`. With receiver grants, Video sync, compact
stereo and channel copying disabled it posts the next receive before
processing the current message. Both callbacks run serially. There is
still only one outstanding request, no parallel decoder and no extra
packet buffer. Confirm `context.mediaReceiveOrder` is `beforeProcessing`.
A normal launch restores `afterProcessing`. Release ignores the argument
and omits the extra timing histograms.

Run `swift test --package-path RelayCore --filter 'RelayMediaMonitorTests|RelayDatagramMediaTests|RelayDeliveryTraceTests'`.
All 20 Debug tests passed. Four focused Release checks passed, covering
the timing arithmetic, compact stereo, copied channels and the launch
guard. Signed iPhone and Mac Debug builds passed verification.

## 3. Replay a faster burst against the original deadlines

```sh
swift run --package-path RelayCore relay-metrics-compare --replay-scheduling phone.json mac.ndjson
```

Use the same [paired windows and synthetic samples](packet-spacing.md#3-replay-identical-fragments-with-two-schedules)
as `--replay-spacing`. The baseline uses the phone's callback spacing.
For each gap **over** 100 ms inside a window, keep the first returning
callback exactly in place. Give all subsequent fragments observed within
1 ms of that return its timestamp. Repeat with 5 ms. Use the original
times to choose each group. A fragment 5.001 ms after the return stays
put even if a neighbor arrived 1 µs earlier. Never move a packet between
windows or manufacture a missing match.

This is deliberately optimistic. It asks what could change if those
followers were already queued and could be processed instantly. We have
no evidence that all of them were ready. A saved trace cannot predict a
different socket's first callback.

Read the output in two ways.

- **Fixed handoff.** Count packets whose second fragment first becomes
  available by the original simulated handoff tick. The windows contain
  ordered pairs. The arrival of the second completes the pair. This
  measures timing eligibility only. It promises neither successful
  assembly nor an audible repair.
- **Adaptive replay.** Run the normal Video sync deadline code again
  with the modified arrival times. Compare whole and partial misses
  before late repair. Count earlier and later handoffs against the same
  sequences in the baseline. Clock adaptation can shift later deadlines,
  even with identical settings. A lower miss count alone does not establish
  preserved lip sync.

Run `swift test --package-path RelayCore --filter 'PacketReplayTests|PacketSpacingTests|MediaTimingComparisonTests'`.
The 16 checks include strict gap boundaries, inclusive drain edges,
no chaining and an unchanged steady stream across all five phases.
In one fixture the first outage grows the target. The next burst starts
at 1,060 ms and its followers arrive at 1,064 ms. Moving them ahead of
the 1,062 ms tick supplies one additional whole packet without moving
any handoff. Earlier missing slots stay missing.

## 4. Did the phone keep sending during each audio gap?

`--media-timing` uses the phone's clock to put two observations on one
timeline. One is the interval between consecutive audio callbacks over
100 ms apart whose Mac submissions were at most 20 ms apart. The other
is the issue time of each ordinary grant, a short message the Mac uses
to check freshness.

For grants, keep only unique consecutive matches on both devices,
without crossing a reset on either side. Select adjacent issue times
more than 20 ms and at most 60 ms apart to include both ordinary grant
cadences while excluding already bunched issues. Call that pair
compressed if the Mac accepted the same IDs at most 5 ms apart.

- **Inside** means both issue times fall strictly inside one selected
  audio gap in the same phone interval.
- **Outside** means neither the pair nor its span touches a selected gap.
  This group can still contain poor delivery or excluded audio gaps.
- Drop pairs touching or straddling either boundary from this comparison.

Count a covered gap once if it contains any eligible pair. Count a gap
with compressed grants once, even if several pairs qualify. The separate
pair totals weight longer bursts more heavily and neighboring pairs can
share a grant. These observations are correlated. They cannot identify
an individual radio or prove that the two paths stalled simultaneously.
The Mac's receipt times establish only the spacing of the same grants.

Run `swift test --package-path RelayCore --filter 'PacketSpacingTests|MediaTimingComparisonTests'`.
All 11 checks passed, including endpoint resets, missing grants, exact
interval edges and several compressed pairs inside one gap.

## 5. Two physical runs on 2.4 GHz

**31 December 2026. Keep normal receive ordering.** The listener heard
frequent breaks with early requests, worse than the preceding session,
then about the same breaks on normal settings. Dialogue stayed in sync
in both runs. Neither run measured display offset or subjective fidelity.

The same iPhone 13 Debug build (`2c0998c`) ran first with the launch
argument and then without it. The running Mac sender stayed on the
earlier packet-spacing build with interactive video priority. The test
called for the same dialogue, iPhone speaker, screen awake and both
devices on 2.4 GHz. The reports confirm speaker output, Video sync,
16-bit compact stereo with channel copying off, 5 ms audio I/O, 1,440
prime frames and a 30–100 ms deadline target. The Mac reported channel 1
at 20 MHz in both samples. The phone's band was not measured independently.
No system packet capture ran.

### Check the whole stream first

The requested clip was 30 seconds. The reports cover longer sessions.
Each had one active interval and about 109 seconds of Mac submission
timing. Each phone stream matched all 220 Mac report chunks. The two
exports at stop and disconnect agreed on media counters and trace.
Count each stream once.

| Measurement | Earlier request | Normal request |
| --- | ---: | ---: |
| Mac signal sample | −71 dBm | −69 dBm |
| Active consecutive callback pairs | 21,158 | 21,150 |
| Callback intervals over 100 ms | 207 | 245 |
| Mean time before requesting again in those gaps | 0.00081 ms | 0.583 ms |
| Maximum time before requesting again in those gaps | 0.0018 ms | 1.582 ms |
| Mean time from request to callback in those gaps | 154.017 ms | 151.321 ms |
| Longest tick-free span in a fragment gap | 8.385 ms | 7.868 ms |
| Mac audio submission intervals over 100 ms | 5 | 7 |
| Phone grant issue intervals over 100 ms | 0 | 0 |
| Mac grant arrival intervals over 100 ms | 321 | 310 |
| Mac packets withheld without a fresh grant | 186 | 243 |
| Slots with no source samples after repairs | 882 / 10,683 (8.26%) | 986 / 10,760 (9.16%) |
| Playback underruns | 3 | 4 |

Compute empty slots using the [Video sync comparison](../../RelayCore/Sources/RelayMetricsCompare/VideoComparison.swift).
A repair that restores only the tail makes that slot partial. Several
adjacent misses can sound like one break. An underrun counts a different
failure where the renderer actually ran out of queued frames.

Posting early removed almost all of the time before the next request.
In normal mode this step already took less than 0.4% of the total
sampled long-gap time. A pending request still waited about 151 ms on
average. This rules out slow reposting as the main cost in this sample.
There was only one run per setting, in a fixed order on a changing
wireless link. The lower full-stream empty-slot rate in the first run
cannot establish a treatment effect.

### Match the bounded prefixes

| Observation | Earlier request | Normal request |
| --- | ---: | ---: |
| Matched audio gaps over 100 ms with source spacing ≤20 ms | 74 | 81 |
| Several audio IDs within 5 ms of return | 74 | 78 |
| Of those, spread over more than 20 ms at the Mac | 68 | 71 |
| Largest qualifying gap, Mac spacing → iPhone spacing | 15.855 → 306.010 ms | 9.865 → 318.280 ms |
| Gaps containing an eligible return pair | 74 | 81 |
| Gaps containing a compressed return pair | 58 | 66 |
| Compressed grant pairs issued inside | 193 / 284 | 181 / 286 |
| Compressed grant pairs issued outside | 349 / 768 | 347 / 757 |
| Grant pairs touching gap boundaries, excluded | 144 | 159 |

For example, the Mac accepted 21 consecutive grants in 1.456 ms in
normal mode. The phone had issued them over 550.609 ms. The earlier
saved trace also showed compressed returns in 44 of 61 covered gaps.
The app's timer and return sends continued through many audio gaps.
This evidence leaves OS scheduling, radio behavior and access point
queueing unresolved. A submission or grant issue does not prove when
the underlying network actually transmitted the message.

### Replay the same input three ways

Each range spans five tick phases of the same data. The last two
columns count additional complete pairs available by their original
handoff. These columns measure alternatives independently.

| Trace | Windows | Packets per phase | Whole misses at phone spacing | Newly on time with 1 ms collapsed | Newly on time with 5 ms collapsed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Previous session | 14 | 2,528 | 188–202 | 0–1 | 0–2 |
| Earlier request | 9 | 2,283 | 240–256 | 0–1 | 4–7 |
| Normal request | 13 | 2,502 | 151–156 | 0–2 | 1–4 |

Mac spacing gave zero whole or partial misses on all three inputs.
Each replay includes only selected contiguous windows in the first
8,192 events per endpoint, before repair. This explains why comparing
two replay percentages as full-session rates would be misleading.
The order of the two runs by misses even reverses between the samples.

In normal mode at phase 3 ms, collapsing 5 ms made two additional pairs
timely at the original deadlines. In adaptive replay, 49 handoffs moved
earlier and 89 later. Whole misses rose from 153 to 154 and partial
misses fell from one to zero. Faster handling cannot deliver audio
during the preceding silence. Do not add buffering or reduce fidelity
based on these results.

**Next isolation test.** Compare the same two devices on another fixed
2.4 GHz channel, holding router, 20 MHz width, positions, clip and
settings constant. Alternate the conditions and repeat before drawing
conclusions. Track both audio gaps and compressed return pairs. The
question is whether the first callback after a gap arrives sooner.
Changing the router requires a separate decision.

All 259 package tests and 18 focused Release comparison tests passed.
Debug and Release produced identical spacing, scheduling and timing
summaries for each trace. The saved trace's original spacing replay
remained byte-identical. Both signed apps verified. Running
`bash scripts/compare-playout-revisions.sh 2dfd33a 4541a5c` matched all
three deterministic render and timing digests. These checks cover
playout code and synthetic samples, independently of the physical link.
