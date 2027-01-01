# Isolating audio delivery, grants and the output route

## 1. Is either receiver unable to run?

Use a matching iPhone report and the Mac log for that stream. Keep the raw
files private. This command works offline and sends no test traffic.

```sh
swift run --package-path RelayCore relay-metrics-compare --isolate-delivery phone.json mac.ndjson
```

A gap starts and ends at consecutive events on the receiving device.
Match both keys uniquely in the sender trace and require adjacent keys,
in order, within one continuous interval at each end. Exclude ambiguous
edges, skipped IDs, pauses and probe boundaries. Compare **elapsed times**
on each device. Subtracting the Mac timestamp from the phone timestamp
would mix unrelated clock origins.

For a receive gap over 100 ms, look for opposite-direction sends strictly
inside the gap on the same worker and clock. On the phone these are
ordinary grants. On the Mac count only fragment zero of each audio packet.
One such observation proves the worker ran at least once. Silence between
observations could reflect scheduling, policy or a lack of work. The
largest span without an observation includes the leading and trailing edges.

### Saved 2.4 GHz runs, reviewed 1 January 2027

Each cell counts gaps with worker progress divided by qualifying gaps.
Use source spacing ≤20 ms for audio and ≤60 ms for ordinary grants.
These cutoffs select cases to study. They do not control playback.
Each trace holds up to 8,192 events, so these are prefix counts.

| Run in acquisition order | iPhone during audio gaps | Mac during grant gaps |
| --- | ---: | ---: |
| [Channel 1](channel-comparison.md) | 42/42 | 63/76 |
| Channel 11 | 47/47 | 82/93 |
| Channel 1 restored | 53/53 | 89/96 |
| [Freshness timing](freshness-recovery.md) | 65/65 | 86/96 |
| [Packet tracing](missed-packets.md) | 41/41 | 61/78 |
| [Repair reserve](delivery-batching.md) | 60/60 | 96/98 |
| Total | 308/308 | 477/537 |

In the reserve run the second fragment of packet 249 and first of 250
were submitted 14.944 ms apart. The phone saw them 314.787 ms apart
and issued 12 grants in between, with at most 30.065 ms between observations.
Across the full run, 93 long gaps had a maximum 0.782 ms before asking
for the next receive and a maximum 314.468 ms pending. Those maxima can
belong to different events. The trace prefix matched 60 qualifying gaps,
excluded four edges and cannot describe the whole run.

**Conclusion.** A worker frozen for the full gap cannot explain those 308
events. The delay lies between Relay submitting and receiving data, which
includes OS queues, wireless transit, DTLS and callback scheduling. Local
send completion alone cannot prove radio delivery. The [cable observation](channel-comparison.md)
and [older paired timing check](media-delivery-scheduling.md#paired-capture-result-usb-attached-same-wi-fi-audio-path)
are useful controls with different limitations. Neither identifies which
hop caused a new gap. Preserve the audio format and playback deadlines.

## 2. How old is a returning grant?

```sh
swift run --package-path RelayCore relay-metrics-compare --grant-delivery phone.json mac.ndjson
```

The phone issues a grant. The Mac can tag new audio with it only if
receipt precedes capture. The Mac rejects captures at 80 ms and grants
at 300 ms since receipt. The phone checks the original grant against
its 400 ms lifetime using its own clock. An ID arriving at the Mac
can already have spent much of this lifetime in transit.

For the last grant before a gap, call its ID B. For each consecutive ID
K in the first 5 ms of returning grants, compute

```text
growth(K) = (MacAccepted[K] − MacAccepted[B])
          − (phoneIssued[K] − phoneIssued[B])
```

With similar clock rates this is the change in delivery time relative
to B. Clock offsets cancel. Positive growth gives a lower estimate of
time already spent because B also took time to arrive. Allow for clock
rate error and microsecond rounding near the limit. The offline count
uses **strictly greater** than the reported limit. It neither labels
audio as rejected nor proves that a smaller increase is safe.

### What happened during the 594.983 ms submission gap?

* Phone grants 895 and 896 were issued 55.017 ms apart. The Mac accepted
  them 871.027 ms apart. Growth was 816.010 ms. The Mac still submitted
  30 packets in the gap. Across the run, the longest phone grant send
  completion took 3.415 ms, which only describes local progress.
* IDs 896–912 covered 469.983 ms of phone time and arrived over 0.867 ms
  on the Mac. For IDs 896–910, growth alone exceeded 400 ms. This was
  the only such burst in the reserve prefix. Channel 11 had two IDs in
  one burst. The other four prefixes had none.
* [Per-packet records](delivery-batching.md) show the phone rejecting
  expired audio on 895, the Mac withholding sequences 3125–3181 on
  expired grants, then waiting at 3182–3183 after probe 919. Submission
  resumed at 3184 on grant 920. There is no evidence that using the
  first ID in the returning burst would have made that audio timely.

From Mac Debug `video-grant-delivery-v1`, `--isolate-delivery` separates
callback-to-next-request work from request-to-next-callback wait for
accepted ordinary grants. Probes, pauses and invalid callbacks break the
measurement. These are aggregate timings, independent of the trace prefix.
The pending span includes OS scheduling. Older reports show unavailable.

**Decision.** Keep the freshness windows, probe rules and cadence fixed.
Delayed grants can explain a long stop in submissions. The many gaps
between regularly submitted audio fragments still require a separate
delivery explanation. Relaxing the expiry rule risks replaying stale audio.

Validation covered 31 focused Debug tests including encrypted loopback,
a fixed 5 ms burst window, exact limit, missing IDs and resets. The
signed Mac Debug build passed verification.

## 3. A requested buffer size is only a preference

All six runs used the Headphones route, Video sync and a requested
5 ms I/O duration. Check the timing samples as well as the last values
in the exported context. The sample mean equalled the maximum within
each run. Observations are periodic and can miss a brief change.

| Runs | Sample counts in acquisition order | Observed I/O | Maximum render frames | Initial prime frames | Reported output latency at end |
| --- | --- | ---: | ---: | ---: | ---: |
| Channel 1, 11, restored 1, freshness, reserve | 248, 231, 226, 221, 269 | 5 ms | 240 | 1,440 | 19.188 ms |
| Packet tracing | 324 | 20 ms | 960 | 1,920 | 4.688 ms |

The listener heard fewer breaks in the 20 ms trial. This single observation
cannot select a better buffer size. Delivery spacing, prime size and
output latency also changed. Adding nominal duration and output latency
does not measure lip sync.

Starting with iPhone Debug `video-session-observation-v1`, the player
records an activation after a successful engine start. The coordinator
reports the existing preference decision. `accepted` means setting the
preference succeeded, `rejected` means it threw, `sharedLease` means
another owner already held the session and `system` means there was no
override. Session activation failure still prevents engine startup.

At the existing control-queue observations, record the first and last
active values, sample count and changes to realized duration, route type
and sample rate. A stopped engine supplies only final render counters
to this history. Each pause or stop retires the activation. The first
16 are retained per stream, with an omitted count and a fresh history
for a new run. No port names, audio samples or new timers are collected.

Use `--isolate-delivery` after Stop Sharing and Disconnect. Compare within
the same output route, realized I/O duration, sample rate and prime size.
Treat mixed sessions separately. An older report or a still-running
activation cannot supply this history. Avoid attributing a speaker result
to headphones even when the requested duration matches.

Both app Debug builds passed signature checks. RelayCore passed 300 Debug
and 283 Release tests, including both XCTest and Swift Testing. Tests
cover an accepted but unrealized preference, transitions that revert,
invalid readings, legacy decoding, bounded history, publication order
and stream/run isolation. Playback preferences, capture, codec, deadlines,
render loop and network policy remain unchanged.

## 4. Physical speaker check on 1 January 2027

**Frequent breaks, still in sync**, per the listener. No separate fidelity
rating or measured audio-to-picture offset. USB prevented simultaneous headphone
use, so treat the speaker as a separate route. The Mac observed Relay
UDP byte counts increasing on Wi-Fi `en0`, channel 1, 20 MHz, −67 to
−69 dBm. The iPhone band was requested but not independently verified.
No router changes. Compact stereo, channel copy off, Video sync, ordinary
receive order. One active listening interval, 4,985 scheduled slots.

The iPhone accepted the 5 ms preference. All 196 active observations
stayed on Speaker at 48 kHz and 5 ms, with first and last reported output
latency of 12.604 ms. Maximum render quantum was 240 frames and initial
prime was 1,440 frames. A stable 5 ms session can still break up.

### Which part of delivery can we isolate?

The Mac timing check covered 1,800 Relay UDP datagrams. Only timestamps,
direction and DTLS record numbers were retained locally. The USB remote
interface returned **zero usable phone-side network records**. Reattaching
it produced no usable counters either. It was detached. The phone endpoint
below is Relay's callback trace. A Mac interface timestamp cannot establish
successful wireless delivery or reveal over-the-air retries.

| Direction through three observations | Adjacent edges | Gaps >100 ms at source / Mac Wi-Fi / destination | Largest destination gap with corresponding earlier spacings |
| --- | ---: | ---: | --- |
| Mac submission → Mac Wi-Fi output → phone callback | 1,497 | 0 / 0 / 13 | 9.706 → 9.687 → 240.194 ms |
| Phone grant issue → Mac Wi-Fi input → Mac acceptance | 272 | 0 / 29 / 29 | 50.011 → 253.103 → 253.188 ms |

**How to audit the join.** This short capture has a particular record
layout. Do not treat it as a protocol guarantee.

1. Separate directions and require the same DTLS epoch. The 1,519 outgoing
   records ran consecutively from 1. Audio began at packet 0 with two
   fragments and no intervening probes or send omissions in this window.
   Map record order to the Mac submission order. Check every adjacent
   spacing. The largest mismatch was 697 µs. Shifting by one position
   raised it to 16,016 µs.
2. Of these keys, 1,503 appeared uniquely in the phone prefix. Keep an
   edge only if both fragments are adjacent in order on both endpoints
   and the interface. A missing observation alone cannot prove loss.
3. For the 281 inbound records, match ordinary grant IDs in this window
   to record sequence numbers. Exclude duplicate keys (379–381), holes
   and nonconsecutive edges. Require matching adjacent IDs in both app
   traces. Across 272 valid edges, Mac interface and Mac acceptance
   spacing differed by at most 1.494 ms. All 29 long gaps were already
   present at Mac input. These are inferred matches checked against
   local timing, with no subtraction of unrelated clock origins.

During 12 of the 13 forward gaps, at least one pair of grants sent
strictly inside the gap more than 20 and at most 60 ms apart reached
Mac Wi-Fi within 5 ms. Compression was also common outside gaps
(30/43 pairs inside versus 96/165 outside, 25 edge pairs excluded).
This supports two-way bunching. It cannot identify the access point,
radio, power management or phone network stack as the specific cause.

### What actually missed playback?

Run `--packet-journeys` on the same app reports. This table covers the
entire listening interval. Several slots can belong to one audible break.
A partial or tail copy can leave part of a slot concealed.

| Evidence at the deadline | Slots | No subsequent repair copy |
| --- | ---: | ---: |
| First callback late | 305 | 161 |
| Only part available | 34 | 27 |
| No callback observed | 23 | 23 |
| Expired at handoff | 16 | 16 |
| Withheld on Mac | 20 | 20 |
| Total | 398 | 247 |

The remaining 151 slots received 90 whole, seven partial and 54 tail
copies. Only 20 of the Mac's 270 rejections were outside a reported pause
(12 without a grant preceding capture, eight expired). Never charge the
other 250 to active playback. The phone initiated no recovery probes.
None of the 134 matched long grant gaps in the prefix yielded growth
over 400 ms in the first 5 ms after return. The largest growth was
258.576 ms. Grant expiry remains possible at smaller growth.

The full Mac sample contained 1,650 grant receive cycles. Maximum time
before rearming was 0.387 ms, maximum pending wait 346.402 ms. In 92
long phone fragment gaps those maxima were 0.924 and 269.853 ms.
All 62 well-matched forward gaps in the bounded prefix contained phone
grant issues. Of 210 matched late assemblies, 183 fell in compressed
return windows (`--delivery-batches`).

### Controlled offline check and decision

`--replay-spacing` held the packets and deadlines fixed for 2,135 slots
across 12 continuous windows at five tick phases. Mac spacing produced
zero whole or partial misses at every phase. Phone spacing produced
154–169 whole and 0–2 partial misses. This simulation excludes grant
expiry, repair, device rendering and audio output.

**Prioritize delivery variability.** The Mac receive loop and a changing
session duration cannot explain this sample. No evidence here justifies
adding playback delay, accepting stale grants or reducing fidelity.
The next discriminating measurement would be a verified phone interface
trace paired with the Mac. Preflight that it actually produces timestamps
before requesting more listening time. If it cannot, keep the forward
boundary at the phone callback. A router-specific cause remains unproven.

Both Release apps also compiled with signing disabled. Device checks used
signed Debug builds. No device reports or packet metadata enter Git.
