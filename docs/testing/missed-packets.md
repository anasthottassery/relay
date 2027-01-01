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
