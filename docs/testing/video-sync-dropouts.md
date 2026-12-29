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
