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
