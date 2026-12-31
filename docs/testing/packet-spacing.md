# Packet spacing on the local network

## 1. Capture a bounded prefix in Debug

`video-packet-spacing-v1` adds an optional `deliveryTrace` to
`snapshot.counters.lastMediaStream`. Existing exports still decode. The
Release transport leaves it absent. No new packets or on-wire fields.

| Event | Mac | iPhone |
| --- | --- | --- |
| Audio | Immediately before each fragment's local send | Entry to the receive callback, retained after stream and format validation and before the age check |
| Ordinary grant | Accepted increasing grant ID | Time on the issuing tick, as used by freshness |

The [monitor](../../RelayCore/Sources/RelayCore/RelayMediaMonitor.swift)
uses each endpoint's local monotonic clock. The first event sets zero.
Callbacks are observed above the OS network stack. They cannot establish
the instant a frame went over the air. No audio, peer names, addresses,
key material or absolute clock origins are recorded in the trace.

The existing serial worker appends into reserved storage. No new task,
timer, file write or lock per fragment. A pause, timeline reset or probe
boundary separates intervals locally. Silent audio still has packet IDs.
Paused or probing reception is excluded. Other stream totals continue
after the trace fills. A manual snapshot can trigger a later array copy,
so use Stop Sharing and then Disconnect for measurements.

The [format](../../RelayCore/Sources/RelayCore/RelayDeliveryTrace.swift)
stores up to 8,192 events per endpoint, including grants. `rowsV1` is
base64 of 12-byte little-endian rows. Each holds a UInt32 microsecond
offset, UInt32 sequence or grant ID, UInt16 local interval, UInt8 fragment
index and UInt8 fragment count. A zero count and index identify a grant.
A value outside the storage range ends the prefix with `truncated` set.
The packed rows occupy at most 131,072 base64 characters. Mac disconnect
logs use the existing numbered chunks and disable escaping slashes.
Keep the exports local. A truncated prefix does not cover the whole run.

For a physical check, use a fresh connection with Video sync and compact
stereo, both devices on 2.4 GHz, the same output route and the display
awake. Share 30 seconds of dialogue. Save [both reports](transport-timing.md#4-repeat-the-physical-measurement)
without pausing or taking a system packet trace.

Verification used 21 Debug tests for monitors, trace storage, grants and
encrypted transport. Five Release tests checked the trace codec and
verified the absence of stream traces on normal and channel-copy loopback.
Both signed Debug builds passed signature checks.

## 2. Match both directions

Run the [paired report command](transport-timing.md#4-repeat-the-physical-measurement)
on the same stream. `--media-timing` now includes a spacing section if
both peers supplied traces. Older reports still show their summaries.

For each direction, join a unique sequence, fragment index and fragment
count, or an ordinary grant ID. Find consecutive destination observations
more than 100 ms apart. Keep a pair only if the exact records are adjacent
at the source in the same order, the IDs are consecutive, and neither
endpoint crossed its own interval boundary. Local interval numbers need
not agree. The media sequence can wrap from UInt32.max to zero.

A source spacing at most 20 ms for fragments or 60 ms for grants flags a
short source interval for inspection. These are descriptive cutoffs above
the usual 10 ms packet and 25–50 ms grant periods. For example, if the same
two fragments were submitted 10 ms apart and received 150 ms apart, the
spacing expanded by 140 ms somewhere between the callbacks. It does not
establish either fragment's transit time. The largest qualifying gap also
shows how many further callbacks followed within 5 ms.

Missing matches, duplicates, skipped records, resets and reversed arrivals
cannot support this inference. Keep their counts separate. A clipped trace
can explain unmatched IDs. Never use the difference in endpoint totals as
a packet loss estimate. Full-stream histograms remain independent.

Run `swift test --package-path RelayCore --filter 'PacketSpacingTests|MediaTimingComparisonTests|RelayDeliveryTraceTests'`.
All ten tests passed, including wraparound, duplicate IDs, strict 100 ms
boundaries, mixed grant and audio IDs, resets and reordered observations.

## 3. Replay identical fragments with two schedules

Run after checking the paired reports. The second input can also be
the Mac's numbered log in NDJSON format.

```sh
swift run --package-path RelayCore relay-metrics-compare --replay-spacing phone.json mac.json
```

The [replay](../../RelayCore/Sources/RelayMetricsCompare/PacketReplay.swift)
accepts Video sync with ordinary compact stereo. It cuts the observation
at every missing, duplicate, reordered or nonconsecutive fragment and at
a boundary on either endpoint. Trim incomplete packets from both ends.
Keep **every** resulting window of at least 100 complete packets. Each
window provides at least one second of source audio. Shorter windows
would give startup a disproportionate weight. The selected population
excludes gaps that crossed resets or missing observations.

For each window, start the same receiver with synthetic 48 kHz stereo
samples. Use each original packet sequence and fragment index twice.
In one pass, deliver at the relative submission times observed on the
Mac. In the other, use the relative callback times observed on iPhone.
The first fragment defines zero independently in each pass. Use Relay's
compact encoder and decoder, reassembler and Video sync deadline policy.
Process arrivals before a coincident tick and retain their exact relative
microsecond offsets. Repeat with five phases of the 5 ms receiver tick.

Stop scoring at the last selected packet. A whole miss has no samples
at deadline. A partial miss retains one compact fragment. All inputs are
assumed fresh to isolate timing. No modeled grant expiry, late render
repairs, hardware, clip contents or display. The result tests whether
delivery timing alone can cause missing audio under these deadlines.
It cannot reconstruct what the listener heard or give a network loss rate.

Run `swift test --package-path RelayCore --filter 'PacketReplayTests|PacketSpacingTests|MediaTimingComparisonTests'`.
Ten tests passed. A 160 ms hold and burst produced misses with the same
packet membership that played without misses at regular intervals.
The tests also cover deterministic repeat runs, incomplete window edges,
sequence wraparound, reset boundaries and insufficient observations.

## 4. Physical run on 2.4 GHz, 31 December 2026

**Finding.** Irregular spacing alone caused missed deadlines in a replay
where every selected fragment arrived. This establishes a mechanism for
breakup. It leaves the exact location of the delay open.

The signed Debug apps used the instrumentation in `27c5527`. The listener
heard a few breaks and reported good sync on the iPhone speaker. Both
endpoints used ordinary 48 kHz compact stereo, Video sync, the existing
30–100 ms target range and 400 ms grant limit. The phone reported 5 ms
I/O and a 1,440-frame prime. The Mac reported channel 1, 20 MHz and
−70 dBm. We requested 2.4 GHz on the phone but could not independently
verify its band. USB served report collection. No system packet capture.

### Keep the three populations separate

1. **Whole session.** The matching Stop and Disconnect exports agreed on
   the media events and stream. All 220 Mac log chunks and the control
   session matched. The Stop export covers 230.3 seconds, two listening
   intervals and 20,205 scheduled slots. Of 358 rejected captures, 277
   overlapped the Mac's paused status. Do not treat this as an uninterrupted
   30-second trial or rank it against the earlier single-interval runs.
   The phone saw 283 active fragment gaps over 100 ms. The longest time
   without a timer tick inside them was 9.00 ms. Across the entire session,
   702 slots had no original samples after repair and 229 were partial.
   These numbers cannot quantify the listener's lip sync or audible breaks.
2. **Trace prefixes.** Both filled. The Mac covered 36.69 seconds and the
   phone 37.28 seconds relative to their own first events. The analyzer
   matched 7,060 unique fragments and 983 ordinary grants. It excluded
   one ambiguous or missing fragment pair and five discontinuous pairs
   at destination gaps over 100 ms. It excluded five discontinuous grant
   pairs. The following counts cover the remaining adjacent pairs only.
3. **Replay.** Fourteen sufficiently long, complete windows contained
   2,528 audio packets and 44 of the 63 qualifying fragment gaps. The
   longest gap fell in a 59-packet window and did not enter the replay.
   The same minimum length applied to every window.

| Matched pair with a destination gap >100 ms | Audio fragments | Return grants |
| --- | ---: | ---: |
| Qualifying pairs | 63 | 98 |
| Maximum spacing at source | 15.726 ms | 55.292 ms |
| Median spacing at destination | 136.298 ms | 141.211 ms |
| Maximum spacing at destination | 256.367 ms | 321.104 ms |

### Follow one gap in both directions

The Mac submitted fragment 1 of sequence 3,235 and fragment 0 of 3,236
**10.416 ms apart**. Their callbacks on the phone were **256.367 ms
apart**. Six further callbacks followed within 5 ms. Neither sequence
nor fragment index skipped at that boundary.

Within that gap, inspect the ordinary grants with IDs 875 through 880.
The phone issued them over 139.997 ms. The Mac accepted all six over
0.491 ms. These spans use two differences on two separate local clocks.
There is no subtraction of the phone's timestamp from the Mac's.
This rules out a phone media queue frozen for that entire 256 ms. It
does not separate the radios, access point and operating-system queues.

### Isolate the effect of spacing

The two passes used identical synthetic samples, IDs, membership, packet
order and deadline code. Only the schedule changed. Each row uses the
same windows with a different initial tick phase.

| Phase | Whole misses at Mac spacing | Whole misses at phone spacing | Partial misses at phone spacing |
| ---: | ---: | ---: | ---: |
| 0 ms | 0 | 188 | 5 |
| 1 ms | 0 | 202 | 3 |
| 2 ms | 0 | 197 | 5 |
| 3 ms | 0 | 192 | 6 |
| 4 ms | 0 | 192 | 4 |

Mac spacing also had zero partial misses at every phase. The 7.44–7.99%
whole-miss range at iPhone spacing is **before repair**. The five phases
are sensitivity checks using the same timing data. We ran one listening
test. Do not extrapolate to unobserved time or compare that range with
the full-session post-repair rate.

**Decision.** Keep the audio format, deadline policy, recovery logic and
wire protocol unchanged. Redundancy for isolated missing fragments would
not supply audio during a period with no deliveries. For the next
2.4 GHz comparison use a different access point or channel, changing
only one condition at a time. Keep the clip, output route and positions
fixed, verify the channel on both devices and compare matched spacing,
deadline misses and listening results across repeated pairs. The display
offset needs its [own measurement](lip-sync-fixture.md).

All 249 package tests passed. Running
`bash scripts/compare-playout-revisions.sh 271868c 6a06515` matched all
three render and timing digests. This checks the playout path independently
of network scheduling or any overhead in the Debug instrumentation.
