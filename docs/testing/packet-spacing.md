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
