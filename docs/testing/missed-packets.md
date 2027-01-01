# Following a missed Video sync packet

## 1. What did the Mac do with this sequence?

Use the negotiated stream UUID and the unsigned 32-bit media sequence together.
The Mac frameizer assigns the sequence when it finishes a 10 ms packet. Input
samples lost before framing have no sequence. The first observable boundary
here is the framed batch entering the live sender. This trace cannot assign
a sequence to a Core Audio callback that never ran.

In a Debug stream with receiver grants, `lastMediaStream.packetDispatch`
records the first 8,192 sequence positions (about 82 seconds at 100 Hz).
The queue owns a byte per position under its existing admission lock.
The first observed ID and wrapping subtraction handle a UInt32 rollover.
Holes stay unknown, reused IDs become ambiguous and a range overrun sets
`truncated`. Existing reports and Release recordings omit this field.

| Last observed state | What the evidence supports |
| --- | --- |
| pending | Admitted, still waiting when sampled |
| invalid, evicted, queueExpired | Local rejection before grant evaluation |
| Specific capture or grant rejection | Eligibility failed at dequeue |
| encodingFailed | No datagrams produced |
| inFlight | Dequeued, final local callback outstanding |
| completed, sendFailed | All datagram completions observed, with zero or at least one local error |
| unknown, ambiguous | Insufficient evidence for a sender verdict |

The send worker serializes diagnostic snapshots with submission. For a
completed packet, Network.framework accepted all its parts locally. Only
the peer can tell us which parts reached its application. Debug log chunks
grow if needed to keep the existing 256-part reader limit. The trace holds
no PCM, peer address, key material or absolute time.

## 2. Which evidence existed at the iPhone decision?

A Debug Video sync receiver records the first validated callback for each
fragment index, its grant eligibility and whether a probe was active. It
records the first completed assembly and the actual playout insertion
result. The serial worker keeps up to 8,192 positions from its first
observed sequence. Its window is independent of the Mac's. A late callback
updates the original position, even after its deadline. No PCM is retained.

At export, `packetReception.missedPositionsV1` contains only affected
sequences. Each fragment offset is relative to the iPhone decision that
produced the row. Negative is earlier, positive is later, null is unobserved.
Offsets round away from zero to whole microseconds. Eligibility and probe
masks use bit 0 for fragment 0. A rejected grant can be unknown or invalidated
as well as too old. The measured callback boundary follows network delivery
and local scheduling. It cannot locate time spent inside the router.

* **Empty** means no original samples survived at handoff.
* **Partial** gives the actual number of retained source frames.
* **Expired** means the output grant check removed otherwise usable samples.
* **Skipped** records positions the stalled timer advanced over. They had
  no handoff. Offsets use the subsequent decision that advanced the clock.

The recovery window describes the active gap or echo recovery at handoff.
The timeline can re-anchor, so repeated decisions are marked ambiguous.
Counts include events beyond coverage. A truncated trace cannot justify a
whole-run conclusion. A live export can still gain late fragments. Use
the stopped export for conclusions about the last observation.

## 3. Did the renderer use the original samples?

A missed position has three more independent outcomes.

1. The writer either refused the slot or published partial audio, a generated
   continuation, a fade or an empty replacement. The grant can expire before a
   late packet reaches the writer. The ring can also refuse an offer.
2. A queued offer competes with the read cursor and the interpolation window.
   Only the render thread knows whether a copy happened. It records whole,
   partial or tail replacement at the copy site. Tail counts include the blend.
3. Even a successful copy may be discarded during a reset. The stopped
   snapshot joins writes, copies and actual cursor jumps by absolute ring
   position. Consumed frames measure source cursor advancement after removing
   discarded ranges. Unread samples at stop are neither consumed nor discarded.
   Interpolation lookahead and downstream hardware prevent an exact claim
   about which samples a person heard.

The Debug producer stores up to 8,192 missed writes per ring. The render
thread appends at most 8,192 copy or discard events into preallocated
storage, publishing a count atomically. Ordinary rendering writes no trace
event. There is no clock read, file access, dispatch or lock in this path.
After writer detach and engine stop, the control queue builds the rows.
Paused rings accumulate under the same stream UUID up to 8,192 rows. A new
stream cannot inherit an older stream's repairs. Event overflow makes cursor
coverage unknown. A missing renderer row is never proof of no repair.

## 4. Join the two reports offline

Use a fresh connection and share a continuous minute with **Video sync**.
Choose **Stop Sharing** in the Mac window, then **Disconnect** once. Save the
iPhone report and either the matching Mac report or its numbered
[Relay log entries](transport-timing.md#4-repeat-the-physical-measurement).
Keep raw reports and the resulting table in an ignored local directory.

```sh
swift run --package-path RelayCore relay-metrics-compare --packet-journeys phone.json mac.ndjson > missed.tsv
```

The summary goes to standard error. Each table row describes one covered
miss or skip. The reader verifies roles and stream ID, requires a stopped
receiver and checks coverage counts. A dash means unavailable. Look up
the sequence in the Mac dispatch trace even when its earlier fragment
timing trace has filled. `macIntervalUS` uses fragment zero of adjacent
sequences within one Mac timing interval. Never subtract it from an
iPhone offset to estimate transit time.

Read `decision` first. For an empty position with no callbacks, contrast
a local rejection with a successful local send or unknown coverage.
For late returns, inspect `fragmentOffsetsUS` in fragment index order,
then compare `assembly`, `offer` and `repair`. A positive offset proves
the validated callback came after that decision. No callback means none
observed before the trace ended. A partial handoff can later receive a
full replacement. Count it once, then analyze repair success separately.

The denominator covers handoffs and explicit timer skips. A sequence
bypassed by an intentional pause, initial anchoring or a timeline reset
without a handoff has no such decision. These rows cannot locate a
physical radio loss or directly measure lip sync.

### When the sequence prefix ends before the render trace

The sender and receiver count sequence positions, including ordinary audio.
The ring records only missed writes. It can therefore report a repair for
a sequence beyond both prefixes. The table appends these rows in write
order, with `receiverUncovered` and an unknown decision. They count toward
render outcomes only. They cannot be counted as absent callbacks. The tool
rejects unmatched writes exceeding the remaining receiver miss count.

This difference mattered on the first physical trial. The receiver details
covered 352 of 357 positions and the ring still had all five remaining
outcomes. An inner join alone would have dropped two successful repairs.

## 5. Reproduce the six-packet burst without changing playback

The field data for sequences 958–963 showed four queued repairs followed
by two refusals. Only the third and fourth queued copies succeeded, one
tail of 452 frames and one whole packet. Can the existing four-slot repair
queue produce this shape even though the last two packets are still usable?

```sh
swift test --package-path RelayCore --filter testSixLatePacketsCanExhaustRepairSlotsBeforeTheNextRender
```

The test uses six synthetic slots. The first is partial. The other five
start empty. Both runs apply repairs with the read cursor at frame 956 and
32 frames of protected interpolation lookahead. The test varies the cursor
seen when the writer offers repairs. The numbers deliberately reproduce
the observed tail length. They are not measured device cursor values.

* If the writer still sees frame zero, the first four offers fill the
  queue. At application time the first two are unusable. The final two
  never got a slot.
* If the writer already sees frame 956, the same two old offers are
  rejected before consuming capacity. All four newer packets can be
  repaired at the same final cursor. The protected samples are identical.

This isolates a possible scheduling interaction. The original device trace
cannot distinguish a full queue from a slot that became unwritable.
It would be premature to increase render work or buffering based on
this demonstration alone.

## 6. Channel 1 field results

### What ran

On 1 January 2027 (local time), the Mac and iPhone ran the signed Debug
apps from `fd8bb69` with the ordinary sender scheduling and receive order. The Mac sampled 2.4 GHz
channel 1, 20 MHz and −69 to −70 dBm on Wi-Fi. The iPhone reported
headphones, Video sync and compact stereo at 48 kHz, with 480 source
frames per packet. There was one active interval. The endpoint report
ended in the user-paused state at disconnect. Keep the paused segment
separate when interpreting sender rejections.

The listener reported fewer breaks with unchanged sync and sound quality.
We did not independently measure the phone's band or the acoustic output.
The table compares the [previous measurement](freshness-recovery.md)
with this one. The rates use the number of positions handed to playback,
since the listening intervals differed in length.

| Observation | Previous | Packet trace |
| --- | ---: | ---: |
| Mac signal samples | −76 to −74 dBm | −70 to −69 dBm |
| Playout positions | 5,573 | 8,202 |
| Initial misses including partials | 384 (6.89%) | 357 (4.35%) |
| Whole misses without any later source repair | 237 (4.25%) | 179 (2.18%) |
| Active fragment gaps over 100 ms | 90 | 89 |
| Render underruns | 3 | 2 |
| Reported session I/O interval | 5 ms | 20 ms |
| Maximum render request | 240 frames | 960 frames |
| First prime | 1,440 frames | 1,920 frames |
| Reported session output latency | 19.19 ms | 4.69 ms |

The Mac's signal was stronger. The observed I/O interval and first prime
also changed with the audio session.
The requested I/O preference, 30–100 ms playout targets, 400 ms freshness
limit, codec and repair policy stayed fixed. These were different runs with
different scheduling and arrival patterns. A causal claim about the improvement
would require a controlled comparison. The listener assessed sync by ear.

### Follow the evidence

All 237 Mac log chunks matched one iPhone stream. There were zero explicit
timer skips. The two sequence prefixes cover 352 of the 357 affected
positions. Every one of those 352 had a successful local send completion.
The Mac withheld eight packets inside its prefix, none matching those
positions. A further 61 of the 69 total grant rejections occurred while the
Mac observed a pause. Rejection counts alone would overstate this cause.

| Initial evidence | Positions | Later render copies |
| --- | ---: | --- |
| First validated callback after the decision | 259 | 101 whole, 41 tails |
| No validated callback observed while active | 49 | 0 |
| Partial at handoff | 34 | 5 partial slots replaced |
| Source removed at output grant check | 10 | 0 |
| Beyond receiver coverage | 5 | 2 whole |
| Total | 357 | 149 |

The first callback was late for 73.6% of the 352 covered misses. Its
median lateness was 21.997 ms. For the 117 in that group receiving no
repair, the median was 50.624 ms. None of the 59 first arrivals over
50 ms late received a repair. Widening a repair queue cannot recover
audio the read cursor has already passed.

The shorter Mac fragment timing prefix supplies adjacent send intervals
for 178 of the misses. Their median was 10.138 ms and maximum 16.097 ms.
There were no IP timestamps for any of the 16,412 received datagrams.
These observations locate delay between local submission and the
validated receive callback. They cannot divide it among sender queues,
the wireless path, the receiver stack and callback scheduling.

The renderer recorded 357 unique sequences including five beyond
coverage (8,219–8,223). All 172 queued repair offers reconcile as
103 whole copies, 5 partial replacements, 41 tails and 23 without a copy.
The tails replaced 14,266 source frames. All 149 repaired positions were
fully consumed by the source node. Three expired positions were discarded
in part or in full. Of the 208 positions without a copy, 29 retained
partial samples. The other 179 used a continuation, a fade or an empty
slot. None of these counts measures distinct audible breaks.

### Inspect one burst

The Mac submitted the two fragments of sequence 958 just 0.052 ms apart.
The phone observed their callbacks 142.818 ms apart. Its first fragment
arrived 98.512 ms before that slot's decision, the second 44.307 ms after.
Each time difference comes from a single clock. The next five packets
completed in a burst. The last fragment of 963 arrived 7.645 ms after
the last fragment of 958.

| Sequence | First callback relative to decision, ms | Assembly relative to decision, ms | Offer | Copied frames |
| ---: | ---: | ---: | --- | ---: |
| 958 | −98.512 | +44.343 | Queued | 0 |
| 959 | +35.525 | +36.330 | Queued | 0 |
| 960 | +27.160 | +27.918 | Queued | 452 |
| 961 | +18.801 | +19.638 | Queued | 480 |
| 962 | +10.324 | +10.981 | Refused | 0 |
| 963 | +1.335 | +1.860 | Refused | 0 |

The same four queued offers immediately preceding a refusal appeared
at sequences 2,143, 3,953 and 6,997. Across the covered positions, only
five refused packets assembled within 20 ms of their decision. The
six-packet test demonstrates a plausible local effect with limited reach.
Prioritize the larger delivery problem. For a future trial, distinguish
a full repair queue from an already consumed or protected slot before
changing admission. Keep freshness and sync targets fixed.

### Verification

Both app signatures passed verification. The previous revision
`424ed7e` and the new app code produced identical deterministic render
and timing digests on regular, grouped and fragmented schedules. A second
comparison compiled the new renderer with `-D DEBUG` to exercise the
recorder explicitly. All three digests still matched. These deterministic
checks do not model the scheduling cost on a physical device.

The full package suites passed in Debug (278 XCTest and 9 Swift Testing)
and Release (264 XCTest and 9 Swift Testing). The offline Debug and Release
readers produced identical 357-row tables.
Per-sequence repair totals, tail frames, retained partial counts and
queued repair submissions matched the independent device counters.
Only these study results belong in Git. The raw reports and joined
table stay local.

The [next physical run](delivery-batching.md#6-physical-check-on-channel-1)
records why the writer refused repairs and compares return bursts across
five earlier traces. The six-packet test also exercises the two new
reserve candidates at the original read position.
