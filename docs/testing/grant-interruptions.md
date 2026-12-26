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
