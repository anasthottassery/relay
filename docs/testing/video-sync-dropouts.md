# Reducing audible gaps at fixed playback deadlines

The [priority trial](low-latency-delivery.md#6-mac-voice-scheduling-trial-28-december-2026)
left 1,045 wholly empty slots and 81 runs of at least six missing slots
before repair. The listener still heard breaks. Keep the Video sync
deadline, primer, filter, grant lifetime and remote source unchanged.

## 1. Recover the unused end of a late packet

The [original repair queue](late-pcm-repair.md) replaced a hole only
when the entire packet was still editable. A late arrival can miss this
cutoff by a single frame while hundreds of frames remain unused.

For example, suppose a 480-frame stereo packet has reached the first
240-frame callback. With 240 frames consumed and a protected 32-frame
filter window, 208 frames remain. Keep frames 0–271 untouched. Blend the
first 48 writable frames into original audio, then copy the other 160 at
their original offsets. A 5 ms callback does not always consume exactly
240 source frames. The consumer computes the offset from its actual cursor.

- The producer checks eligibility before publishing a repair. The render
  consumer checks again in case it progressed or discarded the old stream.
- The absolute frame position distinguishes a slot from later storage reuse.
  Only a wholly missing slot with at least 1 ms left qualifies for a tail.
  Never splice a partial slot after playback starts. It may have valid samples.
- The existing queue still holds at most four repairs. The render loop does
  no allocation or waiting. No repair advances the read or write cursor.
- Count tails and their restored frame spans separately. A tail includes
  its blend and cannot also count as a complete repair. These counters
  describe an edit before render, not a guarantee that the listener heard it.

The new option defaults off in this step. The app will select it explicitly.
Run `swift test --package-path RelayCore --filter 'RelayLatePCMTests|RelayPCMRenderRingTests|RelaySpeakerOnsetTests'`.
All 16 passed, including the 44.1 and 48 kHz stereo cases, wraparound,
the filter boundary, stale destination rejection and playback onset.

## 2. Conceal short losses without holding back the next packet

**EXPERIMENTAL.** Recovery can restore real samples that arrive late.
Concealment is a short estimate for a still-empty deadline. It cannot
restore dialogue lost during a long outage. Neither operation changes the
number of frames, clock feedback or the sequence of any future packet.

[RelayPCMConcealment](../../RelayCore/Sources/RelayCore/RelayPCMConcealment.swift)
retains two consecutive real 10 ms packets. At a whole miss it compares
the last 5 ms to offsets of 2.5–15 ms. A coarse search and a full-rate
local refinement use summed squared differences divided by the energy
of both windows. A common lag keeps the stereo channels aligned.

- At a normalized error of at most 0.15, continue the matched cycle,
  blending from the previous boundary, sustaining up to 10 ms and fading
  to zero by 30 ms. These are tuning choices, not listening guarantees.
- With no match, taper the last usable frame to zero over 1 ms. Empty
  history, silence or an invalid boundary leaves the slot silent.
- Never train on predictions. Pass original and partial packets unchanged.
  A sequence jump, partial, discard, or new stream breaks the history.
  Replacement slots keep their original sequence and hole status so real
  PCM can supersede them. No lookahead, extra timer or render-thread search.

Run `swift test --package-path RelayCore --filter RelayPCMConcealmentTests`.
Four tests passed. In the four-second, 48 kHz stereo replay, eight synthetic
delivery holds from 110 to 230 ms caused 37 whole misses. The new path
prepared 20 continuation slots and restored 2,832 tail frames. Against a
sample-aligned, independent ideal ring, summed left-channel absolute error
fell from 3,559.78 to 1,698.89. Every 5 ms callback matched the old path
in frames rendered, consumed, queued and clock correction. All previously
exact callbacks stayed exact. The input is a deliberately periodic test
signal. This cannot establish a percentage improvement for speech or Wi-Fi.

## 3. Enable the two paths on iPhone Video sync

`video-gap-repair-v1` uses the bounded estimator on the existing serial
playback writer. It runs before ring publication, outside the real-time
callback. Full handoff time includes that work. The PCM write timer still
covers ring publication only. The renderer checks any replacement against
its latest read cursor. The Continuity preset keeps its old behavior.

A paused or detached writer, hard recovery, invalid buffer or rejected
write must drop its history. Starting a new stream constructs a new
estimator. Check `context.gapTreatment` for `tail-repair+causal-30ms-v1`.
All four events below accumulate per connection. Use a fresh connection
per test. Keep the old missed-deadline and recovery counters.

| Event | Meaning |
| --- | --- |
| `continuationSlotsQueued` | Predicted 10 ms slots submitted successfully, including the taper |
| `fadeSlotsQueued` | Slots with just the short fade to silence |
| `repairedTailPackets` | Whole misses with an original suffix restored by the consumer |
| `repairedTailFrames` | Source frames used in those suffixes, including the blend |

An estimate can later be repaired. Do not sum queued estimates and repairs
as a measure of audible output. The simulator ran all three
`RelayIOSTests/RelayPlaybackWriterTests`, including full repair after a
prediction and a discard followed by silence. Both apps built and passed
signature checks. Listening on an actual device remains a separate test.

## 4. Compare source coverage honestly

Use the [receiver comparison workflow](controlled-video-comparison.md)
for repeated same-format trials. In a report from this build, let `C` be
all concealed slots at handoff, `P` slots with partial data at handoff,
`W` subsequent full repairs of whole misses, `R` full repairs of partial
slots, and `T` suffix-only repairs. A tail can come only from a whole miss.

- Slots with no original samples after repair = `C − P − W − T`.
- Slots with some original samples remaining incomplete = `P − R + T`.
- Together those add to `C − W − R`. A suffix cannot make a packet whole.

Predictions move neither total. The six-slot burst rate still describes
handoff before repairs. Older reports have zero suffix repairs. The scorer
rejects impossible counts before subtraction. The complete package suite
passed 232 tests, including the coverage calculation and invalid counts.
