# Delivery batching and repair admission

## 1. Isolate the wait before a burst

Start with the same paired Debug exports used for the
[packet journeys](missed-packets.md). Use ordinary two-part compact
stereo and Video sync. Keep the reports local.

```sh
swift run --package-path RelayCore relay-metrics-compare --delivery-batches phone.json mac.ndjson
swift run --package-path RelayCore relay-metrics-compare --replay-scheduling phone.json mac.ndjson
```

The new report reuses the consecutive matches from `PacketSpacing`. It
compares local intervals on each endpoint. A gap qualifies when two
adjacent iPhone callbacks are over 100 ms apart and the same fragments
were submitted at most 20 ms apart on the Mac. This includes gaps
between halves of one audio packet. A reset, duplicate, reordered
fragment or missing match cuts the run.

For each qualifying gap, start a fixed 20 ms window at the first
returning callback. The window corresponds to the largest render request
in the [previous headphone run](missed-packets.md#6-channel-1-field-results).
Count a compressed window only if the same returning fragments span
over 20 ms of Mac submissions and include at least two final fragments.
The first observation is included. This test excludes the preceding
silence from both spans. It describes scheduling at application boundaries.
It cannot tell which network hop or operating system queued the data.

The number of final fragments estimates how many packets could complete
within the window. When a stopped phone report includes missed sequences,
the overlap line counts only confirmed late assemblies with a uniquely
matched final fragment. This gives a denominator independent of the longer
packet history. Callbacks in one 20 ms window may cross a render boundary.
No inference about queue saturation follows from the window alone.

## 2. Results from five saved experiments

| Debug trace | Qualified gaps | Compressed windows | With ≥6 final fragments |
| --- | ---: | ---: | ---: |
| Channel 1 baseline | 42 | 41 | 38 |
| Channel 11 | 47 | 47 | 47 |
| Restored channel 1 | 53 | 52 | 50 |
| Channel 1 freshness study | 65 | 64 | 63 |
| Channel 1 packet study | 41 | 41 | 41 |

All five timing traces reached their event cap. Compare only the matched
prefix. In the packet study, 139 of 264 observed late assemblies had a
matched final fragment. Of those 139, **125 fell inside compressed
windows**. For the return at sequence 958, callbacks covered 18 final
fragments in 19.329 ms. The corresponding submissions spanned 159.794 ms.
The earlier [six-packet example](missed-packets.md#inspect-one-burst)
examines the subset that missed its handoff.

Three independent checks narrow the investigation.

* Across the whole stream the Mac submitted no consecutive packets over
  100 ms apart. Its slowest observed local send completion took 6.13 ms.
  There is no remote delivery confirmation in that measurement.
* The iPhone saw 89 active fragment gaps over 100 ms. The longest interval
  without a receiver tick during those gaps was 8.21 ms. Between callbacks
  the phone requested the next receive within 4.34 ms at worst. The longest
  wait from request to callback was 281.59 ms. The media queue kept running
  during the long waits. The reports lack IP receive timestamps.
* Replaying ten contiguous windows (2,682 packets) over five tick phases
  yielded zero whole misses at Mac spacing and 79–85 at phone spacing.
  Moving the first 5 ms of each burst to the first returning callback
  made at most one additional packet available by its original tick in
  each replay. This model assumes fresh grants and excludes hardware.

Keep the socket strategy and playback deadlines fixed. Making the receive
loop faster after delivery has little leverage in this replay. The data
does support checking whether an old repair attempt can prevent a newer
one from being considered when several return together.

## 3. Separate repair refusal from a missed copy

Previously, a refusal could mean either no free candidate storage or
a position already behind the reader. Debug reports now include an
optional `admission` field in each render row. The packet journey command
appends it as the last column. Older reports show a dash. The field records
the writer's actual decision, without estimating eligibility from timestamps.

* `primary` means the offer entered the ordinary queue.
* `tooLate` means the read cursor had already consumed or protected too
  much of the slot at the producer check.
* `full` means there was no free candidate slot.
* `invalid`, `noSlot` and `grantMismatch` distinguish invalid PCM, no
  matching hole and a different grant on a partial packet.

The writer's existing expiry check runs first. The render thread still
checks the actual read cursor and interpolation lookahead independently.
A queued offer with no copy is distinct from a refused offer.

## 4. Keep the copy budget fixed

A 960-frame callback at 48 kHz advances about two 10 ms positions.
The writer may see the cursor from before that callback. In the
[six-packet test](missed-packets.md#5-reproduce-the-six-packet-burst-without-changing-playback)
the first two offers are already unusable by the next opportunity to copy.
Two additional candidates let the renderer consider the fifth and sixth
offers without moving their deadlines.

Video sync with tail recovery now admits six candidates in FIFO order.
The underlying storage uses eight cells to retain a power-of-two index
mask across counter rollover. At 48 kHz stereo, PCM scratch storage goes
from 15 to 30 KiB per active ring. Only the writer copies a candidate
into that scratch storage. Continuity mode still has no repair queue.

The renderer snapshots the publication count once. It checks at most
six candidates and copies at most four, with the same grant checks at
offer, read cursor protection, lookahead and tail blend as before.
Once four copies succeed, the rest of that snapshot are retired. No
repair is carried into a later callback. No new audio is appended.
Additional CPU work is bounded by two extra eligibility checks on
the renderer and two extra candidate copies per batch on the writer.

The new `reserve` admission value records at least four outstanding
offers at the writer's check. A reserve offer is useful only when a copy
succeeds. Concurrent draining means the label alone cannot prove what
the previous build would have done. Check the copied and consumed frames.

The six-position test compares the original limit, an earlier cursor
advance, and the reserve at the original cursor. The reserve must match
the earlier advance sample for sample. Separate tests hold all six
positions writable to verify the four-copy limit, exercise wrapping
stereo storage at both sample rates and discard pending candidates.

## 5. Compare timing and output with tail recovery enabled

The original revision check runs the video playout clock with whole-slot
repairs. This optional mode exercises the iPhone tail path with both
observed callback sizes. It keeps the same synthetic Float32 inputs,
5 ms deadline ticks, 48 kHz stereo and 10 ms packets for each revision.

```sh
bash scripts/compare-playout-revisions.sh 543ac94 e5bea65 --video-tails
```

For each revision the script compiles the actual playout and renderer
sources from Git. It plays no audio and does not switch branches. The
first group renders 240 frames every 5 ms. The second renders 960 frames
every 20 ms. Regular, grouped and fragmented schedules run at each size.
Compare the digest over timing, source cursor, occupancy, target and
stereo samples. A mismatch deserves investigation. The dedicated
six-packet admission test covers a case where restored source samples
are intentionally different.

The synthetic schedules do not reproduce the phone's operating system
or include the cost of network I/O. Use a physical run to check sync and
quality on the actual route.

## 6. Physical check on channel 1

The signed iPhone build from `e5bea65` ran against the same Mac sender
used for the packet study. On 1 January 2027 local time the Mac reported
channel 1, 20 MHz and −67 to −65 dBm while Relay's UDP byte counts rose
on Wi-Fi. The phone reported headphones, ordinary compact stereo and Video
sync. The listener heard frequent breaks and said the sound stayed in sync.
There was no independent measurement of the phone's band, audiovisual
offset or perceived fidelity.

| Observation | Previous packet study | Reserve check |
| --- | ---: | ---: |
| Active playout intervals | 1 | 2 |
| Session I/O interval | 20 ms | 5 ms |
| Maximum render request | 960 frames | 240 frames |
| First prime | 1,920 frames | 1,440 frames |
| Output positions | 8,202 | 6,744 |
| Missed initially, including partials | 357 (4.35%) | 445 (6.60%) |
| Whole misses with no source repair | 179 (2.18%) | 286 (4.24%) |
| Render underruns | 2 | 8 |
| Expired at handoff | 10 | 55 |
| Active fragment gaps over 100 ms | 89 | 93 |

The fresh run ended paused. It had two active intervals, a different
render cadence and more delivery disruption. It cannot estimate the
causal effect of the new policy. Its 4.24% whole miss rate is close to
the [earlier 5 ms observation](missed-packets.md#6-channel-1-field-results)
of 4.25%. The runs were not controlled repeats.

### Which stage could actually help?

Both reports and all 445 missed positions matched. No timer positions
were skipped. The 268 late assemblies break down as follows.

| Writer decision | Positions | Result |
| --- | ---: | --- |
| Already too late | 145 | Median assembly 57.533 ms past handoff |
| Primary candidate | 123 | 79 whole, 31 tails, 3 partial upgrades and 10 without a copy |
| Reserve candidate | 0 | No fifth or sixth candidate needed |
| Queue full | 0 | No refusal due to capacity |

The renderer consumed all 113 repaired positions. Tail copies restored
7,994 frames including the blends. The reserve improved the six-packet
test, but **no reserve slot was used on this device run**. Expanding
the limit again cannot address the 145 refusals observed here.

After removing every partial or repaired position, the remaining
286 whole misses have five distinct observations.

| Observation | Positions |
| --- | ---: |
| First callback after handoff | 172 |
| Source existed but failed freshness at handoff | 55 |
| No validated active callback observed | 43 |
| Withheld on the Mac | 11 |
| No eligible fragment by handoff | 5 |

These positions do not equal individual audible interruptions. Some
contained generated continuation or fades. Several can form a single gap.

### Delivery and recovery

The longest delay from a callback to requesting another receive during
a gap was 0.782 ms. Waiting for the next callback reached 314.468 ms.
Receiver ticks continued, with at most 6.107 ms without a tick in those
gaps. The report had no IP receive timestamps for the 13,610 datagrams.

In the matched prefix, all 60 qualifying gaps were followed by compressed
windows. Of the 268 late assemblies, 187 had matched final fragments,
173 inside those windows. At five tick phases, replaying 2,226 positions
in twelve windows produced zero whole misses with Mac spacing and
175–187 with phone spacing. Collapsing the first 5 ms of returning
callbacks recovered only two to four additional packets by the original
ticks. The larger opportunity precedes that first return.

There was one 594.983 ms gap between Mac submissions. Sequences
3,120–3,124 were submitted but expired at iPhone handoff. Mac grant expiry
then withheld 3,125–3,181. The next two positions waited for an ordinary
grant after probing. Sequence 3,184 was both the next Mac submission and
the phone's first fresh output after recovery. Only eight withheld
sequences in this stretch reached an empty handoff before reset.
Recovery to fresh output took 415 ms on the phone. Across the stream,
88 of 160 Mac rejections occurred during an observed pause.

Keep the four-copy bound, the current deadlines, PCM format and freshness
limits. Investigate the delay between submission and the first returning
callback, including the reverse grant path. Isolate the sender, wireless
path and phone scheduling with independent timing evidence before
attributing network loss. A future physical test needs a matching
20 ms route and reserve usage to measure the admission benefit.

### Verification

The original three comparisons matched with the default script. All six
comparisons with tail recovery enabled also matched across `543ac94`
and `e5bea65`. The new admission path intentionally restores two extra
positions in the targeted six-packet test without moving the cursor.
Debug and Release readers produced identical delivery summaries and
445-row packet tables. The previous 357 rows retained their original
columns, with unknown admission detail. The raw exports stay local.

All 292 Debug tests (283 XCTest, 9 Swift Testing) and 277 Release tests
(268 XCTest, 9 Swift Testing) passed. The iPhone Debug build passed
signature verification and was installed for the listening check. The
existing Mac process and the router settings stayed unchanged.
