# P6 — Playback-buffer evaluation procedure

## Purpose

Compare a fixed frame target with the adaptive controller under repeatable audio input. Do not treat a successful build or a Core unit test as evidence that physical playback is interruption-free.

## Unit checks

Run from the repository root:

```sh
swift test --package-path RelayCore
```

The deterministic tests verify that the queue stays within its frame limit, drops pending audio before new audio when needed, includes scheduled frames in its capacity decision, and that the controller increases and decreases only under its defined conditions. They do not simulate a network or audio device.

## Device comparison

Keep these conditions constant across runs: iPhone and Mac, operating-system versions, Wi-Fi network, Mac output route, fixture, negotiated PCM format, and run duration. Use the bundled mono fixture first. Use the stereo fixture afterward to make sure the queue's frame accounting does not depend on channel count.

1. Build and run the current iOS and Mac apps. Connect, start the deterministic audio fixture, and verify that the Mac report contains `playbackBuffer` with a 40 ms initial target for the default 48 kHz format (1,920 frames).
2. On the Mac, choose a 20, 40, or 60 ms initial target, turn adaptation off, and select **Apply to Next Stream**. Start the same fixture from iOS. The 12-packet/120 ms maximum remains the hard queue bound.
3. Repeat those fixed-target runs for 20, 40, and 60 ms. Then choose the same initial target, turn adaptation on, select **Apply to Next Stream**, and rerun with otherwise identical conditions.
4. Use one connection per run, then disconnect so each run gets a separate report. Repeat each configuration at least three times. A five-second fixture is useful for format checks; use a longer sustained source for stability and resource observations. Record the test configuration alongside both endpoint reports.
5. Compare Mac `underruns`, `overflowChunks`, `overflowFrames`, occupancy min/max/average, target changes, and arrival-interval/jitter values. Compare iOS send duration, successful audio bytes, and packet counts. Use Instruments separately for CPU and memory; P6 does not sample them in-app.
6. Listen during each run and record audible interruptions and route. Reports cannot establish audible quality or one-way latency by themselves.

The report supports comparison; it does not declare a winner. Relay has no agreed maximum latency or acceptable underrun rate yet, so preserve the observed results and choose thresholds only after reviewing real-device evidence. If adaptive mode reduces interruptions but raises the target above the agreed latency budget, it has not met P6's definition of done.

## Current limits

- The app measures packet delivery time when decoded audio reaches its playback queue. TCP batching can produce bursty intervals.
- The occupancy estimate ends at AVAudioPlayerNode's rendered completion and excludes mixer and device latency.
- The bounded overflow policy intentionally trades old pending audio for recency under sustained overload. The resulting dropped frames are reported separately from TCP delivery.
- P6 does not add network impairment controls, perceptual audio scoring, automated Instruments collection, or real-device CI.
- The hardware comparison is pending until runs are performed on actual iOS and Mac devices.
