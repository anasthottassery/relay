# Measuring lip-sync with a local reference clip

Run this from the repository root on macOS. No external libraries are needed.

```sh
swift scripts/generate-lip-sync-fixture.swift
open .build/Relay-Sync.mov
```

The generator accepts an alternative output path ending in `.mov` and refuses
to replace an existing file. Keep the movie in ignored build storage. Only the
generator and these instructions belong in Git.

## Reference

Two minutes, 60 frames/s, 48 kHz stereo PCM, 60 events. The first mint frame
and the start of a 40 ms tone share the same presentation time at seconds
1, 3, …, 119. The four-frame highlight makes the transition visible. Use
its **leading edge**. Each small ruler tick represents 100 ms. Each video
frame represents roughly 16.7 ms. The initial sine sample is zero. In the
generated file the first nonzero sample at each event was one sample later
(about 0.021 ms). The encoded tracks each started at zero and ran for 120 s.

## Compare the same clip twice

1. Play it locally on the Mac with sharing off. Record screen and speaker
   together using a separate camera with audio. Keep the playback app,
   camera and output placement consistent. This captures the baseline
   offset of the display, player and recording setup.
2. Use both updated apps. Connect and explicitly start sharing. Confirm
   Mac speakers are silent, then replay from the beginning. Lock the
   iPhone after one minute. Stop sharing at the end and save both reports.
3. In a video editor, measure audio onset time minus first mint frame time.
   Positive values mean late audio. Subtract the baseline offset. Compare
   early, middle and final markers and count any missing tones separately.
   A 60 fps recording alone limits visual precision to about one frame.
4. Repeat on the other Wi-Fi band in the same positions. Record the band,
   signal if known, speaker route, display state, build label and run ID.
   Check [recovery events](media-recovery.md) and
   [catch-up behavior](../architecture/reclaim-playout-delay.md) alongside
   the recording. A recurring two-second pattern can hide whole cycles of
   delay. Match from the first event and verify the last.

The silent intervals are deliberate. Also play dialogue and music to judge
continuous breakup, pitch and pauses. The fixture verifies the timing of
the source. Only a device recording can measure the complete playback path.
