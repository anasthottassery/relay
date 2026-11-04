# P4 — Audio test harness and baseline

## Purpose and boundary

P4 makes the existing iPhone-to-Mac audio path testable with repeatable inputs. The microphone, generated tone, bundled WAV fixture, and imported audio file all feed the same `RelayAudioEngine` frameizer and `RelayTransport.send` path.

The P4 accounting baseline was **48 kHz, mono Float32 PCM** with 480 frames per 10 ms packet. P5 now extends the negotiated wire formats and converter path; see [P5 — Audio format and stereo contract](../architecture/p5-audio-format.md). When a finite source ends with fewer than one normal packet's frames remaining, Relay sends a shorter final payload instead of dropping those samples.

`RelayPCMFrameizer` lives in RelayCore because chunk accumulation and fixed-size framing do not depend on AVFoundation. The iOS `PCMFrameizer` validates converter output and passes interleaved mono or stereo Float32 samples to the shared implementation. `RelayAudioSource` owns source-specific setup and cleanup; the engine owns format validation, frame boundaries, sequence numbering, and packet creation.

## Sources

- **Microphone:** AVAudioEngine input tap. This preserves the original live source and exercises platform capture.
- **Generated tone:** deterministic 440 Hz, 48 kHz mono Float32 samples, emitted in 480-frame blocks for five seconds by default.
- **Bundled mono WAV:** five-second 440 Hz, 48 kHz PCM16 input. AVAudioFile decodes it before it enters the common Float32 transmission pipeline. This is the reference run.
- **Bundled stereo WAV:** five-second stereo PCM16 with 440 Hz on the left and 880 Hz on the right. P4 used it for format inspection; P5 supports transmitting it with negotiated stereo L/R Float32 PCM.
- **Imported audio file:** AVAudioFile decodes a user-selected audio file. P5 accepts one- or two-channel PCM and converts its sample representation, interleaving, or sample rate to the negotiated wire format where needed.

The fixture generator is `scripts/generate-relay-audio-fixtures.swift`. From the repository root, regenerate the assets with:

```sh
swift scripts/generate-relay-audio-fixtures.swift RelayIOS/Relay/AudioFixtures
```

The output WAV files are source fixtures and should be regenerated only when the test signal or fixture format changes.

## Repeatable mono baseline procedure

1. Build and run RelayMac and RelayIOS on the same local network. Confirm the Relay Hello exchange and leave the connection idle for a few seconds so the per-connection ping measurements are established.
2. On iOS select **Bundled mono fixture (5 s)** and start the source. Do not change the Mac output route during a run.
3. Confirm the Mac plays the tone and that the iOS status reaches **Audio source completed**. Listen for interruptions; the current report cannot prove what reached the speaker.
4. Wait two seconds for Network.framework send completions and receiver scheduling to settle. Save a metrics report on both endpoints.
5. Pair reports by `context.peerSessionID`. Repeat at least three times with the same build, devices, network, source, output route, and connection procedure. Record any audible interruption or setup difference beside the report files.
6. Compare reports from the same endpoint role with `relay-metrics-compare`. Treat changes as observations until a product latency/reliability budget is agreed.

The deterministic five-second fixture contains 240,000 source frames, exactly divisible by the 480-frame normal packet size. An ideal completed send produces:

| Measurement | Expected value for audio only |
|---|---:|
| Audio packets | 500 |
| Audio payload bytes | 960,000 |
| Encoded Relay packet bytes | 965,000 |
| Framed bytes submitted to Network.framework | 967,000 |
| Mac frames handed to AVAudioPlayerNode | 240,000 |

These figures include the current 10-byte Relay packet header and four-byte TCP stream prefix. Control messages and ping/pong traffic add their own control bytes and packets. These are **expected counters from the fixture's frame count**, not a claim that a real-device baseline has already been measured. A missing packet, send failure, decode failure, or scheduling failure should be investigated rather than normalized away.

The stereo fixture is now an end-to-end P5 test. Select **Bundled stereo fixture (5 s)**; the UI should show stereo and the agreed wire format. Verify that left and right outputs remain distinct.

P7 includes the same mono and stereo fixtures in the Mac app for the reverse Mac→iPhone test path. See [P7 — bidirectional audio](../architecture/p7-bidirectional-audio.md) for the independent stream lifecycle and device procedure.

## What P4 measures and what remains unmeasured

P3 reports provide packet and byte counts, application-level sequence discontinuities, RTT samples, send/decode failures, and Mac audio buffers/frames scheduled. Source reports add source ID, decoded sample rate, channel count, sample representation, file extension where applicable, source frame count, and duration. File paths and audio samples are not written to the report.

P6 now adds a bounded Mac playback queue, fixed/adaptive target settings, underrun and overflow counters, and an upstream occupancy estimate based on pending frames plus AVAudioPlayerNode buffers not yet reported rendered. This estimate excludes downstream mixer/device latency and is not proof that frames were heard. See [P6 — adaptive playback buffer](../architecture/p6-adaptive-playback.md) and its [evaluation procedure](p6-buffer-evaluation.md). CPU and memory still require Instruments. One-way end-to-end latency is not inferred from unsynchronized device clocks.

The repeatable fixture and expected packet counts establish an **accounting baseline**. Real-device audibility, latency, sustained performance, and run-to-run variation still require executing the procedure on an iPhone and Mac and saving the resulting reports.
