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
