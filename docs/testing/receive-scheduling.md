# Receiving bursts without adding playback delay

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
