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
