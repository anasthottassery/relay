# What a withheld packet can tell us

**Decision.** Keep the Video sync targets, render prime, grant ages, recovery
policy and transport unchanged for the [four device trials](controlled-video-comparison.md).
A sender rejection cannot identify a Wi-Fi loss or an audible gap by itself.

## What the endpoints see

A freshness grant is a numbered message the iPhone issues while listening.
The Mac attaches a number received by the start of capture. When audio comes
back, the iPhone can use its own grant issue time to bound the age of that
audio. No comparison of the two devices' clocks is needed.

```mermaid
sequenceDiagram
    participant P as iPhone
    participant M as Mac
    P->>M: Ordinary grant
    M->>M: Capture then check source age and eligible grant
    M->>P: PCM fragments carrying grant ID
    P->>P: Validate at arrival and again before real PCM handoff
    alt Listening paused
        P->>P: Invalidate and stop issuing grants
        M->>M: Existing grants age out if capture continues
    else Prolonged stall
        P->>M: Recovery probe
        M->>M: Clear grants
        M->>P: Echo probe
        P->>M: New ordinary grant after timely echo
    end
```

- The [iPhone](../../RelayIOS/Relay/RelayTransport.swift) disables playout on
  pause. The [Mac](../../RelayMac/Relay/RelayTransport.swift) requests a player
  pause but keeps the capture path available. Silence from the source can
  still produce packets. The phone stops issuing grants until listening resumes.
- [Sender admission](../../RelayCore/Sources/RelayCore/RelayMediaFreshness.swift)
  requires a valid capture timestamp less than 80 ms old and a grant received
  by capture time that is still less than 300 ms old at submission. Startup,
  a probe, a delay and an old capture can all leave a packet ineligible.
  The queue's separate 80 ms age starts at enqueue.
- The [sender](../../RelayCore/Sources/RelaySecurity/RelayDatagramMedia.swift)
  counts a failed stamp in both `senderWithoutFreshGrant` and
  `senderDroppedPackets`. Never add these counters together. The iPhone's
  400 ms grant bound includes the grant trip to the Mac, time before capture,
  transport back and any subsequent wait before the check. It is an upper
  bound on age. It cannot measure the offset between picture and sound.
  See [backlog recovery](media-recovery.md) for the probe rules.

## Controlled counterexamples

Run `swift test --package-path RelayCore --filter RelayGrantInterruptionTests`.
The [fixture](../../RelayCore/Tests/RelayCoreTests/RelayGrantInterruptionTests.swift)
uses real grant state transitions and separate simulated endpoint uptimes.
Every 5 ms tick delivers the previous tick's messages before making decisions.
Capture continues every 10 ms. The model omits sockets, reassembly, playout,
rendering and OS scheduling. Interruptions start at 1,000 ms.

| Interruption | Duration | Mac packets withheld | Sent audio packets erased by the fixture | Recoveries |
| --- | ---: | ---: | ---: | ---: |
| None | 0 | 0 | 0 | 0 |
| iPhone pauses | 500 ms | 25 | 0 | 0 |
| Grants to Mac missing | 500 ms | 25 | 0 | 0 |
| Grants to Mac missing | 200 ms | 0 | 0 | 0 |
| Audio and echoes to iPhone missing | 200 ms | 0 | 20 | 0 |
| Audio and echoes to iPhone missing | 500 ms | 6 | 45 | 1 |

During the 500 ms pause and grant outage the last grant arrives at 955 ms,
expires at 1,255 ms, and the next arrives at 1,505 ms. The Mac withholds
the same 25 captures from 1,260 through 1,500 ms. The phone accepts media
through 1,255 ms only in the outage case. During pause the phone has
invalidated the IDs and discards arriving audio intentionally.

During the 500 ms forward outage the last complete arrival is at 995 ms.
The phone starts probing at 1,445 ms. The first probe reaches the Mac at
1,450 ms and stops new submissions. The first successful echo returns at
1,505 ms. New media arrives at 1,515 ms. Some sender rejections can therefore
be a **consequence** of a forward outage. A fourth test shows an 80 ms old
capture rejected after only 70 ms in the queue with healthy grant traffic.

## What to check in physical runs

The previous unmatched sessions provide clues for the next test. Both
ended with listening paused. No IP receive timestamps were available.

| Existing measurement | A | B |
| --- | ---: | ---: |
| Mac captures withheld for failed stamps | 653 | 710 |
| Total sender drops, including those withheld | 653 | 710 |
| Sum of Mac capture callback intervals | 347.40 s | 161.46 s |
| iPhone scheduled slots × 10 ms | 339.52 s | 153.31 s |
| Datagram callback gaps over 100 ms per 10,000 intervals | 8.44 | 19.87 |
| Complete packet gaps over 100 ms per 10,000 measured intervals | 38.28 | 84.71 |
| Stale real outputs per 10,000 scheduled slots | 3.83 | 3.91 |

The time spans have different boundaries. Subtracting them cannot measure
pause duration. The reports lack timestamps for individual rejections.
The same pattern is compatible with withheld packets during pause, recovery
or active playback. Avoid assigning those totals to audible gaps.

For each interval histogram, sum buckets above the inclusive 100 ms edge
(indices 6 onward) and divide by that histogram's sample count. The complete
packet figures were **127 / 33,174** and **127 / 14,992**. Intervals reset on
a timeline reset. They omit gaps across resets. The datagram callback series
can include time outside active listening. Both series measure callbacks
seen by the app. Device scheduling and the wireless link remain possible
sources of delay.

Use the same sender and stop without pausing during the controlled comparison.
If long gaps persist, separate sender rejections by admission reason and by
listening state at the Mac. Correlate bounded sequence ranges at submission,
assembly and missed deadlines. Keep device timestamps local. Check whether
recovery started before or after the missing range. That evidence should
precede any change to a grant deadline or a buffer.

## Physical trials on 2.4 GHz · 27 December 2026

See the [four-trial result](video-sync-24ghz-20261227.md) for the procedure
and playback outcomes. The order was B, A, A, B. We matched each iPhone
session ID to one Mac control summary. Its capture and media summaries came
from the same Relay process within 100 ms of that log entry.

### Where the gaps appear

Both long-gap columns count intervals over 100 ms per 10,000 intervals of
that type. The maximum gap uses the active stream counter, which spans
recovery. The complete-packet interval histogram resets during recovery.

| Trial | Longest Mac capture interval (ms) | Long datagram callback gaps | Long complete packet gaps | Max active gap (ms) | Max iPhone enqueue (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 10.984 | 59.16 | 211.79 | 1,205 | 0.075 |
| 2 | 11.011 | 39.54 | 147.84 | 1,078 | 5.261 |
| 3 | 10.940 | 39.16 | 161.16 | 565 | 46.084 |
| 4 | 10.853 | 56.51 | 212.04 | 910 | 0.289 |

The B trials had **more long gaps before enqueue in both pairs** even
though their maximum enqueue times were below 0.3 ms. The earlier build
had one enqueue over 20 ms, in trial 3. Its timer includes observation.
Capture cadence was steady across the four runs. This directs the next
measurement to the interval from capture through receiver callbacks. A
stalled receiver queue could delay both grant issuance and callbacks.
None of 94,904 datagrams supplied IP receive timestamps, so we cannot tell
when the radio delivered the bytes relative to those callbacks.

### How much time did recovery occupy?

| Trial | Mean grant age at assembly (ms) | Recoveries | Probes issued | Minimum probing time | Mac failed stamps | Stale outputs at handoff |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 140.5 | 14 | 98 | 4.20 s | 551 | 45 |
| 2 | 128.1 | 13 | 117 | 5.20 s | 561 | 33 |
| 3 | 125.2 | 9 | 23 | 0.70 s | 210 | 34 |
| 4 | 153.4 | 17 | 89 | 3.60 s | 451 | 37 |

The receiver's [grant clock](../../RelayCore/Sources/RelayCore/RelayMediaFreshness.swift)
allows the first probe immediately. Each further probe in the same recovery
requires at least 50 ms. Every recovery here ended with an accepted echo.
The lower bound is therefore **(probes issued − recoveries) × 50 ms**.
For trial 1, (98 − 14) × 50 ms gives 4.20 seconds across the run. The bound
omits waiting before the first probe and after the last one. It measures a
receiver state, not audible silence. Do not add it to missing-slot time or
subtract it from Mac rejection counts.

Every Mac sender drop was a failed stamp. Trial 2 withheld more packets
than trial 1 despite fewer whole misses. Trial 4 had the most whole misses
and fewer failed stamps than trials 1 and 2. A failed stamp can accompany
recovery and the total does not reveal the trigger. Similarly, grant age
at assembly includes both directions and only covers completed packets.

**Next diagnostic.** Distinguish a receiver timer that ran late, an ordinary
grant that did not reach the Mac in time, an old capture and a probe that
deliberately blocked submission. Record bounded counters and sequence ranges
at those transitions and at first missing output. Keep clocks local to each
endpoint. Test with the same deadline and priming settings so a larger buffer
cannot mask a regression.
