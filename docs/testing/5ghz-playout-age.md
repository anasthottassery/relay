# Playback timing on 5 GHz and the age of delivered audio

## Device comparison, 2026-12-19

**Both runs failed movie lip-sync acceptance.** The listener heard substantially
fewer breaks on the [2.4 GHz run](residual-playback-gaps.md) than before the
partial PCM change, with noticeable lag. On 5 GHz the listener reported a
much worse delay of several seconds. No instrument measured the offset.

Both used `partial-pcm-playout-v1`, iPhone 13 and 48 kHz stereo Float32.
The listener confirmed 5 GHz on both devices. The Mac channel check during
playback timed out. A check after playback showed channel 36, 80 MHz width,
−83 dBm signal and −94 dBm noise. Earlier 2.4 GHz checks showed channel 1
and −79 to −74 dBm. We could not repeat closer to the router. These two
runs do not isolate the effect of Wi-Fi band.

| Measurement | 2.4 GHz, 1E5443FF | 5 GHz, EED786F4 |
| --- | ---: | ---: |
| Active intervals | 1 | 1 |
| Post-warmup emitted deadlines | 17,606 | 11,463 |
| Post-warmup incomplete packets | 560 | 6,044 |
| Of those, partially preserved | 87 | 155 |
| Whole silent substitutions after warmup | 473 (2.69%) | 5,889 (51.37%) |
| Peak receiver deadline target | 300 ms | 300 ms |
| Sampled mean playback queue occupancy | 130.45 ms | 61.75 ms |
| Largest active complete-packet callback gap | 1,306 ms | 1,569 ms |
| Playback underruns / overflows | 12 / 1 | 114 / 0 |
| Receiver resynchronizations | 13 | 152 |
| Control ping timeouts, whole run | 0 | 113 |
| Largest Mac capture callback interval | 10.92 ms | 10.87 ms |

The rate measures whole silent substitutions divided by emitted deadlines
after one second. It excludes partial packets, output pauses and renderer
underruns. It cannot measure perceived silence duration. Runs differed in
duration. Counts from the renderer, control and reassembly span the run.
Both reports ended with a user pause and a control connection abort (53).
Neither separates screen-off performance from screen-on performance.

The 5 GHz receiver preserved 37,320 original frames across 155 packets,
but missed too many whole deadlines for that to solve continuity. The
Mac capture callbacks remained regular. No IP receive timestamps were
available. The data cannot distinguish sender backlog, Wi-Fi or access
point behavior, receiver scheduling and combinations of these. A smaller
playback queue coincided with worse sync. Lowering that queue alone is a
poor first response to this result.

## Controlled playback experiment

Run this from the repository root.

```sh
swift test --package-path RelayCore --filter RelayPlayoutAgeTests
```

The [test](../../RelayCore/Tests/RelayCoreTests/RelayPlayoutAgeTests.swift)
uses the actual live deadline policy and one virtual clock for both ends.
Each source sequence represents a new 10 ms packet. The control delivers
every 10 ms for 30 seconds. Both impaired cases deliver every 15 ms from
second 3 until second 18, then return to 10 ms. One delivers the newest
available sequence, skipping older ones. The other delivers every sequence
in order. In the latter case 500 packets have accumulated **before** the
receiver by second 18. Returning to the source rate cannot drain that
backlog. This is a synthetic scenario, independent of the physical reports.

| Delivery | Peak age on arrival | Peak age at playout | Peak queued packets | Resets | Concealed deadlines |
| --- | ---: | ---: | ---: | ---: | ---: |
| Regular | 0 ms | 80 ms | 9 | 0 | 0 |
| Freshest available | 5 ms | 90 ms | 10 | 0 | 500 |
| Queued in order | 5,000 ms | 5,300 ms | 31 | 12 | 427 |

Playout age here is the time from simulated creation to the receiver
emitting a complete packet. It excludes speaker rendering. The test deliberately
introduces five seconds of upstream delay. It demonstrates that a small
receiver queue can accept stale audio. It cannot tell which layer, if any,
held that much real audio. Skipping packets costs continuity, so evaluate
both metrics together.

## Follow-up

The [backlog recovery comparison](media-recovery.md) uses the same paced
FIFO with a receiver-issued freshness check. The [delay recovery experiment](../architecture/reclaim-playout-delay.md)
covers a temporary burst and recurring bursts. Physical lip-sync acceptance
remains open.

## Next experiment at the time of this report

Measure how far an arriving packet trails the sender's current capture position.
Use a shared source timeline or bounded clock-offset estimate, and an
independent flash/click recording for true lip-sync. Never directly subtract
unrelated device clocks. Distinguish forward jumps from late recovery in the
reset counter. Compare a controlled fresh-start recovery against the current
policy under paced backlog, true capture pauses and ordinary short bursts.
Keep pause, interruption and user stop authoritative. No automatic restart
of sharing is part of this experiment.
