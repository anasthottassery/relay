# Reducing delivery gaps without extending the playout deadline

## 1. Reduce work per stereo packet

The [paired trace](transport-timing-20261228.md) showed gaps in both
directions with the receive timer still running. The first experiment
reduces traffic without changing network targets, capture cadence or the
number of samples played. It does not assume Wi-Fi speed or band.

| 48 kHz stereo, 10 ms | V2 | Optional V3 |
| --- | ---: | ---: |
| Frames and channels | 480 × 2 | 480 × 2 |
| Payload bytes per packet | 3,840 | 1,920 |
| Datagram count per second | 400 | 200 |
| Bytes per second including Relay headers | 400,000 | 200,000 |

These are application bytes before DTLS, IP, Wi-Fi and control traffic.
Fewer datagrams should reduce work on a busy path. A single missing V3
fragment costs 5 ms of audio instead of 2.5 ms. Actual airtime and break
rates require physical measurement.

**EXPERIMENTAL.** V3 is an optional DTLS extension to the
[Float32 contract](../architecture/p5-audio-format.md). The V1 audio format,
V1/V2 datagrams and fixture protocol remain unchanged. Use V3 only with
negotiation, a nonzero grant and 48 kHz stereo. The RLYD version is 3.
The V2 grant header stays 40 bytes. Total wire payload is 1,920 bytes,
indices 0 and 1 each carrying 960 bytes. Reject mixed versions or grant IDs.

[Conversion](../../RelayCore/Sources/RelayCore/RelayCompactPCM.swift)
rounds interleaved samples to little-endian signed 16-bit integers. It clamps
out-of-range peaks and maps nonfinite inputs to zero. Quantization sacrifices
precision. It introduces no codec lookahead, frame aggregation or resampling.
Each decoded half restores 240 Float32 stereo frames before partial playout.
The other half can still repair the same slot before render.

Run `swift test --package-path RelayCore --filter 'RelayCompactPCMTests|RelayMediaGrantTests|RelayMediaTests|RelayPartialPCMTests|RelayLatePCMTests'`.
All 29 passed, including reversed halves, malformed headers, exact stereo
order, both half-loss cases and late completion at the original sequence.

## 2. Negotiate compact delivery independently of playback

`compact-transport-v1` adds two optional fields on the existing paired
control channel. The iPhone advertises `supportsCompactPCM` in hello when
**Compact Wi-Fi audio** is enabled. The Mac selects `usesCompactPCM` on
the stream offer only when both grant support and 48 kHz stereo are present.
An absent flag preserves the legacy path. Reject an unadvertised upgrade.
The setting applies on reconnect. Debug builds start enabled for this
experiment. Release builds start at the original precision unless opted in.

Use one stream per connection. Check `context.mediaWirePCM` for `s16le`
or `f32le`. Payload bytes at capture and after decoding remain Float32.
The transport byte counts and datagram counts show the difference.
Compare absolute gap durations and rates per scheduled slot. A different
fragment count changes the denominator of per-datagram rates.

The encrypted loopback test transfers one full 480-frame stereo packet
in two datagrams, with the same 30 ms initial target. Six malformed
submissions first exercise release of every reserved send slot.
Run `swift test --package-path RelayCore --filter 'RelayCompactPCMTests|RelayDatagramMediaTests|RelayMediaGrantTests'`.
Both apps built and passed code-signature verification. The 18 checks
passed, and the legacy Float32 replay matched the pre-change digests.
