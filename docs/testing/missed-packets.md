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
