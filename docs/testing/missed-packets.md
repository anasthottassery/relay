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
