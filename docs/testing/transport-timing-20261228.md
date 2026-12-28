# Video sync on 2.4 GHz · 28 December 2026

**Finding.** Audio delivery was uneven while the receiver timer kept
running. Recovery then withheld new audio for substantial periods. The
listener reported frequent breaks with perfect lip-sync. Keep the current
latency settings while isolating where delivery becomes uneven.

## What we measured

One `recovery-timing-v1` stream on an iPhone 13 with headphones, Video
sync, 48 kHz stereo, 5 ms session I/O, 1,440-frame first prime, 30–100 ms
adaptive target and the existing 400 ms grant limit. The listener identified
the band as 2.4 GHz. The connection lasted about seven minutes. The Mac
capture interval spanned **64.92 seconds**, consistent with the iPhone
timer measurements. We used the [paired analysis](transport-timing.md)
on the Stop Sharing export. The disconnect export had the same media data.
All 15 Mac log chunks matched the stream. The control session also matched.

| Observation | Measurement |
| --- | ---: |
| Whole 10 ms slots still missing after repair | 1,695 / 5,528 (30.66%) |
| Partial slots still incomplete after repair | 37 / 5,528 (0.67%) |
| Post-warmup runs of ≥6 whole misses before repair | 108 |
| Render underruns | 29 |
| Longest active gap between complete packets, including recovery | 1.79 s |

The whole count is 1,876 concealed minus 45 partial minus 136 repaired
whole slots. Eight partial slots were repaired. Scheduled slots exclude
time when the timeline was stopped. These figures cannot measure seconds
of audible silence. This run had more missing audio than either current
build trial in the [earlier comparison](video-sync-24ghz-20261227.md).
It was a separate session under uncontrolled radio conditions.

## Delivery before recovery

| Local observation | Result |
| --- | --- |
| Mac capture interval, maximum | 10.88 ms |
| Mac pending queue wait / local send completion, maxima | 0.61 / 3.82 ms |
| Mac submission gaps over 100 ms | 17 |
| iPhone active fragment callback gaps over 100 ms | 158 |
| Longest stretch without a receiver tick inside any of those gaps | 6.66 ms |
| iPhone playback enqueue, maximum | 0.165 ms |
| Ordinary grant issue intervals on iPhone | All 1,115 above 50 ms and at most 55.90 ms |
| Ordinary grant arrival intervals on Mac | 163 over 100 ms, 404 at most 1 ms, maximum 466.35 ms |

The phone issued grants regularly, yet the Mac observed bursts. The
ranges above exclude boundaries such as a probe or a pause. They are
endpoint-local distributions, not paired transit times. A fast local send
completion does not prove over-the-air transmission. The receiver timer
evidence weighs against a long stall of its serial worker. None of 23,065
datagrams had an IP receive timestamp. These measurements cannot separate
Wi-Fi airtime, router queues, OS networking and delayed socket callbacks.

The first recorded failed stamp was for sequence 536. For lower sequence
numbers the phone already recorded 22 long fragment gaps and 15 runs of
whole misses. Removing grant checks would leave these early gaps unexplained.

## What recovery contributed

The Mac processed 6,492 submission candidates. It recorded 5,794 local
completions and 698 failed stamps. The rejection reasons reconcile exactly.

| Reason | Packets |
| --- | ---: |
| Waiting for a new grant after a recovery probe | 453 |
| Eligible grant at least 300 ms old on the Mac | 225 |
| No retained grant received by capture time | 20 |

Eleven recoveries followed three consecutive expired real outputs. One
followed a stall in assembly. All twelve reached fresh audio again. The
iPhone spent **5.61 s** waiting for acceptable probe replies, followed by
**2.89 s** waiting for the first usable handoffs. That totals **8.50 s**
from triggers to fresh outputs, averaging 708 ms with a maximum of 1.66 s.
This includes time the network might still have been stalled. It cannot
be added to missing-slot time or interpreted as entirely avoidable delay.

The incident cap retained eight complete recovery examples. In all eight,
the first fresh iPhone output matched the sequence and grant of the Mac's
first submission after rejection. For example, the longest recovery ended
at sequence 1,150 with grant 223. The Mac recorded a 1.16 s submission gap,
and the iPhone measured 1.29 s probing and 1.66 s to fresh output. These
durations overlap. The cap omitted 154 Mac and 177 phone incidents. Counts
and histograms cover the entire stream. The CLI's returning-fragment
comparison excludes probing, so it answers a different question.

**Next experiment.** Hold the sender, clip, output route, deadline and
recovery policy fixed. Compare repeated trials on the same network with
the Mac on Wi-Fi and wired to the same router, keeping the phone on 2.4 GHz
if a wired path is available. Compare both grant arrival bursts and active
fragment gaps, then time to fresh output. This can help separate the Mac's
wireless hop from the rest of the path. Do not relax the age limit based on
this run alone.
