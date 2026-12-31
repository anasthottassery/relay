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
