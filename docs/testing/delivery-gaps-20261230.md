# Where the audio stalls on 2.4 GHz · 30 December 2026

**Keep audio quality, Video sync and the freshness limits unchanged.**
The iPhone's media worker kept running while fragment callbacks stalled.
Small messages sent back to the Mac also arrived in groups. When delays
became long enough, the Mac rejected captures and temporarily stopped
submitting new audio. Both stages matter.

## What each endpoint can see

```mermaid
flowchart LR
    A[Mac capture] --> G{Fresh grant?}
    G -->|Yes| S[Mac submits PCM]
    G -->|No| D[Drop this capture]
    S --> F[DTLS over local Wi-Fi]
    F --> R[iPhone fragment callback]
    R --> P[Check age, assemble and play]
    T[iPhone timer] --> H[Issue grant]
    H --> W[Return over DTLS]
    W --> M[Mac accepts grant]
    M --> G
```

A grant is a small message that lets the Mac label a new capture with an
ID the phone recently issued. This limits the age of audio the phone will
play. Issuing a grant and receiving it provide a second view of the same
connection. Neither endpoint needs the other device's clock.

The [comparison tool](transport-timing.md#6-compare-both-directions-before-blaming-audio-processing)
uses the full stream's counts. Each column below represents one new
connection with one listening interval. Match by stream ID, verify all
15 Mac log chunks and the control session, then count the matching Stop
and Disconnect exports once. The [earlier headphone runs](video-sync-dropouts.md#10-test-lossless-channel-copying-on-24-ghz-30-december-2026)
and new speaker runs use the same Debug build `b6e9ca7`. Only the first
column enabled channel copying. Keep the output routes separate.

| Endpoint measurement | Headphones, copy | Headphones, normal | Speaker, trace attempted | Speaker, trace off |
| --- | ---: | ---: | ---: | ---: |
| Mac channel 1 signal sample (dBm) | −69 | −67 | −69 | −63 |
| First to last Mac submission (s) | 72.56 | 59.92 | 171.98 | 88.69 |
| Mac submission intervals >100 ms | 2 | 1 | 5 | 9 |
| Mac PCM submissions ≤1 ms apart | 442 / 7,201 | 371 / 5,972 | 1,053 / 16,887 | 536 / 8,547 |
| iPhone complete packets ≤1 ms apart | 2,298 / 7,130 | 1,233 / 5,877 | 2,159 / 16,615 | 1,700 / 8,298 |
| Longest local send completion (ms) | 6.42 | 1.51 | 2.05 | 2.17 |
| Active iPhone fragment gaps >100 ms | 161 | 90 | 230 | 161 |
| Longest time without a timer tick inside these gaps (ms) | 7.04 | 9.62 | 7.89 | 14.82 |
| Longest ordinary grant issue interval (ms) | 55.77 | 56.22 | 56.98 | 55.65 |
| Mac grant arrivals ≤1 ms apart | 1,244 / 2,263 | 791 / 1,746 | 1,521 / 4,569 | 1,516 / 2,687 |
| Mac grant arrivals >100 ms apart | 209 | 152 | 368 | 258 |
| Longest Mac grant arrival interval (ms) | 391.33 | 405.45 | 1,044.72 | 540.21 |
| Retained fragment gaps at sequences below the first rejected capture | 8 | 13 | 4 | 4 |

All four used compact 48 kHz stereo, Video sync, 5 ms I/O, a 1,440-frame
prime, the 30–100 ms target range and a 400 ms grant limit. The Mac
reported 2.4 GHz channel 1. The iPhone band was requested but could not be
verified from the reports. The runs differ in duration and signal. Use
them to locate recurring patterns. Raw counts cannot rank the builds.

## Follow the speaker run without a trace

The Mac submitted 6.3% of PCM packets within 1 ms of the previous one.
At the iPhone, 20.5% of complete packet intervals were that short.
Use `mediaPacketArrivalInterval` here. Two fragments from a single packet
can arrive together even on a healthy path. Whole packets exclude failed
assemblies and intervals across timeline resets, so the denominators differ.

1. **The receiver kept running.** Fragment callbacks resumed at sequence 18 after
   260.90 ms without a fragment. During this gap the longest stretch
   without a tick on the same serial queue was 5.52 ms. No gap across
   the four runs contained a tick stall over 20 ms. In a [controlled
   receiver hold](transport-timing.md#5-validate-the-diagnosis-with-an-injected-delay)
   the longest tick stall was 142.80 ms. Holding only the source gave
   6.02 ms. A responsive queue still depends on the OS delivering callbacks.
2. **Delivery was uneven in both directions.** The first rejected capture
   was sequence 156. Four earlier gaps occurred at 18, 100, 124 and 142.
   On the return path none of the 2,696 ordinary grant issue intervals
   was 20 ms or less. Yet 56.4% of Mac arrival intervals were at most
   1 ms and 258 exceeded 100 ms. Only four intervals skipped grant IDs.
   This pattern extends beyond audio decoding. Congestion from either
   direction could still affect both streams of traffic.
3. **Freshness checks can extend a gap.** The Mac processed 8,870
   captures. It submitted 8,548 and rejected 322. Of these, 101 had
   expired grants, 190 were waiting for a grant after a probe and 31
   had no grant predating capture. The longest submission interval was
   1.02 s. Queue wait never exceeded 1.09 ms. The phone completed six
   recoveries in 3.10 s total, including 1.94 s probing. These times can
   overlap. Relaxing the checks risks
   playing stale dialogue and would leave the early gaps unexplained.

The listener heard some breaks with good sync in that run. After repairs,
580 of 8,521 slots (6.81%) had no original samples and 110 were incomplete.
There were nine render underruns. Substituted samples can keep the output
queue full. None of these counters is a count of audible interruptions.

## Treat the failed measurement separately

With the USB timing interface active the listener heard audio ahead of
video. A planned 38-second paired capture exceeded its window. Both
capture processes were stopped and verified closed, but the command
timed out without a usable trace. The app reports survived. They show
a 2.51 s maximum complete-packet gap, four recoveries and three returns
to fresh audio. One recovery ended before fresh output. Exclude this
run from listening comparisons. Timing instrumentation, signal and
playback duration differed. We cannot attribute the perceived lead to
the trace, quantify it from these reports or treat it as a preset change.

The phone supplied no IP receive timestamps in any of these four runs.
[An earlier paired trace](media-delivery-scheduling.md#paired-capture-result-usb-attached-same-wi-fi-audio-path)
showed uneven spacing before app delivery on a different build. A quick
local send completion cannot establish when a packet went over the air.
A busy radio, an access point queue and OS delivery can produce similar
endpoint measurements.

## Decision and verification

Both directions show long gaps and closely spaced arrivals. The exact
hop remains open. Keep channel copying off
by default. Do not increase buffering, reduce precision or relax the
grant check on this evidence.

A future route comparison can hold the phone on 2.4 GHz and alternate
only the Mac between Wi-Fi and Ethernet on the same router. Verify the
actual media interface, keep the speaker route, clip and positions fixed,
and compare both directions in repeated pairs. If both improve, the Mac
wireless hop or the extra shared airtime becomes a stronger suspect.
Persistent gaps would direct attention to the remaining path. Check
[physical audio/video offset](lip-sync-fixture.md) separately.

```sh
swift test --package-path RelayCore
bash scripts/compare-playout-revisions.sh c1ff8b4 28886de
```

All 240 package tests passed. The deterministic replay matched every
render and timing digest before and after the offline analysis change
for regular, grouped and fragmented delivery. It does not measure the
display, headphones, speaker hardware or the physical network.
