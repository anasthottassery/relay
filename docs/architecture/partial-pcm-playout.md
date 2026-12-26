# Preserve valid PCM when a packet misses its deadline

**EXPERIMENTAL** · Build `partial-pcm-playout-v1` · live iPhone receiver

**Current behavior.** This document describes the network deadline. In Video
sync with V2 grants, [late PCM repair](../testing/late-pcm-repair.md) can now
replace an untouched fallback in the render ring. The deadline remains counted
as a miss and the sequence advances once.

## Why this change

The [saved reports](../testing/residual-playback-gaps.md) include partial
reassembly expirations and missed playout deadlines. They cannot tell us how
often those two events describe the same packet. We can reproduce one
avoidable consequence of a missing fragment without guessing the radio cause.

A 10 ms packet of 48 kHz stereo Float32 holds 480 frames × 8 bytes = 3,840 bytes.
Relay sends four independently authenticated 960-byte fragments. Losing one
leaves 360 frames, or 7.5 ms, still available. The old deadline policy replaced
the whole packet with zeroes. The new policy keeps those 360 frames unchanged
and treats the missing 120 frames as a gap.

## Receiver behavior

1. Keep full-packet delivery, validation, scheduling, and admission unchanged.
   Only complete packets can start the stream. The first anchor still needs
   one valid full packet.
2. At an existing deadline with no complete packet, inspect only unexpired
   fragments for the exact expected sequence in this stream's reassembler.
   The fixed fragment size divides evenly by both supported frame sizes.
   Respect the shorter last fragment at 44.1 kHz.
3. Copy received bytes to their original frame offsets. Start missing spans
   as silence. Where an adjoining sample is available, taper it toward zero
   within the missing span for at most half a millisecond. A boundary uses
   the previous emitted packet or a queued complete successor only if adjacent.
   Left and right channels use the same gain independently. No extra waiting.
4. If no eligible fragments exist, emit the existing silent packet. Advance
   the sequence exactly once. A late completion can inform future deadlines.
   It cannot overwrite or replay the partial audio. Pause replaces the
   reassembler and timeline, including the cached previous output.
5. Keep all recovery on the receive queue. The audio render callback,
   sender, wire format, clock settings and 80–300 ms delay policy are unchanged.

These fades only smooth edges. They cannot reconstruct missing samples, fix a
long outage, or prevent a render underrun. Holding one prior output adds at
most one PCM packet to the existing bounded state.

## How to read the reports

A deadline with incomplete audio still counts as concealed, even if some
frames survived. The following fields in `context` are per receiver.

| Field | Interpretation |
| --- | --- |
| `partialPlayoutPackets` | Subset of `streamConcealedPackets` that retained at least one authenticated fragment. |
| `partialPlayoutRetainedFrames` | Original source frames preserved across those packets. Excludes all generated fades and silence. |
| `postWarmupPartialPlayoutPackets` | Subset of `postWarmupConcealedPackets` with retained data. |

Subtract post-warmup partial packets from post-warmup concealed packets to
count whole silent substitutions after startup. Divide by post-warmup outputs
only if nonzero. Do not count intentional source silence, skipped deadlines,
or renderer underruns as silent substitutions. A late completion or expiration
may describe a packet already counted in the partial subset.

## Reproduce

```sh
swift test --package-path RelayCore --filter RelayPartialPCMTests
```

The deterministic comparison drives 1,000 non-silent packets through the
old and new paths with identical arrival times. It removes one fragment from
100 packets and all fragments from 10 others. The comparison checks each
emitted sequence at the same 5 ms worker ticks. The measured synthetic results were
110 whole silent substitutions in the old path and 10 in the new path, with
36,000 original frames retained (750 ms spread across the ten-second test).
This is a deliberately damaged fixture. Its loss rates are not estimates
of the user's Wi-Fi conditions or a percentage improvement in audible quality.

Run the [two-band listening check](../testing/residual-playback-gaps.md)
on physical devices. If partial hits are rare, prioritize complete packet gaps,
sender drops, worker stalls and renderer timing before further concealment work.

## Verification scope

The six partial PCM tests passed, including the mixed-loss comparison,
all supported formats and fragment positions, short final fragments,
stereo fades, sequence wrap, late completion, expiry and accounting.
The full working checkout passed 144 core XCTest cases, 12 security XCTest
cases and 9 Swift Testing cases. The iOS Simulator and Mac builds passed.
The physical iPhone build passed local signing verification. No physical
listening result is available for this build yet.
