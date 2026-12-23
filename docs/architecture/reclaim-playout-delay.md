# Reclaiming playback delay after a Wi-Fi burst

## Decision

V2 receivers can now lower an allowance they previously raised. This revises
[the original adaptive policy](adaptive-network-playout.md) for negotiated
streams. V1 stays unchanged. [Backlog recovery](../testing/media-recovery.md)
handles stale upstream audio. This change deals with a different failure where
the link has recovered and Relay itself retains the delay.

## Why both clocks matter

After a single late burst the network target used to rise from 80 ms to as
much as 300 ms and stay there. Adjusting only a target number does not remove
queued samples. Simply emitting the packets sooner moves the queue into the
iPhone renderer.

1. On new forward progress, sample how many packet intervals lie between the
   current deadline and the newest buffered sequence. Hold that observation
   for drift feedback until more packets arrive. Repeatedly measuring the
   same draining batch had made a bursty sender look slow.
2. For the separate decision to speed up, check actual headroom **every**
   deadline. Require 300 consecutive complete outputs with at least six packets
   ahead and within four packets of the current target or better. Missing
   audio, a new delay increase, a worker skip or thin buffer restarts the
   observation. Sustained bursts therefore retain their allowance.
3. Shorten the 10 ms interval by 0.5% while eligible. Every 200 accelerated
   outputs reclaim 10 ms. Stop at the 80 ms initial target. No sequence jump
   or deletion is needed. Report accelerated outputs as `catchUpPackets`.
4. The local `isCatchingUp` flag travels only from playout to the render ring.
   The existing interpolator consumes samples at the matching rate (divide
   the normal step by 0.995). Stereo keeps one phase. The independent clock
   drift correction remains bounded at ±2,000 ppm.

These settings are **experimental**. Catch-up slightly raises pitch and can
take about 40 seconds to recover 200 ms of delay. The result needs music and
dialogue listening tests. The 80 ms network allowance still excludes capture,
transport, the render queue, the output route and display timing.

## Reproduce

```sh
swift test --package-path RelayCore --filter 'RelayDelayRecoveryTests|RelayPlayoutAgeTests'
```

In a 60-second virtual test, delivery pauses for 260 ms starting at second
one. The clock test uses a scaled 4.8 kHz render ring, 10 ms PCM packets
and 5 ms worker ticks. It isolates scheduling from the grant and DTLS tests.

| Delivery after the first hold | Original final age | Updated final age | Accelerated outputs |
| --- | ---: | ---: | ---: |
| Normal, 48-frame or 410-frame render requests | 285 ms | 85 ms | 4,000 |
| Another batch every 260 ms, 48-frame requests | 390 ms | 285 ms | 0 |

Age here ends at network playout. Both isolated-burst cases had zero further
concealment and render underruns after second three, and no ring overflow.
Final ring occupancy differed by at most two scaled samples. Repeated bursts
still impose visible lag. The suite also exercises ±1,000 ppm source drift
and wraparound. These tests cannot certify perceived movie sync. Follow the
[device checklist](../testing/media-recovery.md#device-acceptance-still-required)
with reports labeled `lip-sync-recovery-v1`. Compare offsets before and after
a stall with at least 45 seconds of stable playback after recovery.
