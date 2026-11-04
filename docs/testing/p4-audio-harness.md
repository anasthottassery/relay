# P4 — Audio test harness and baseline

## Purpose and boundary

P4 makes the existing iPhone-to-Mac audio path testable with repeatable inputs. The microphone, generated tone, bundled WAV fixture, and imported audio file all feed the same `RelayAudioEngine` frameizer and `RelayTransport.send` path.

At this phase the accepted transmission format remains **48 kHz, mono, non-interleaved Float32 PCM**. Normal audio payloads contain 480 samples, or 10 ms. When a finite source ends with fewer than 480 samples remaining, Relay sends those samples in one shorter final payload instead of dropping them. The Mac receiver derives the final frame count from the payload length under the fixed format. A source with another sample rate, channel count, or sample representation is rejected with a visible error; conversion and stereo transmission are P5 work.

`RelayPCMFrameizer` lives in RelayCore because chunk accumulation and fixed-size framing do not depend on AVFoundation. The iOS `PCMFrameizer` is a thin adapter that checks the platform buffer and passes its mono Float32 samples to the shared implementation. `RelayAudioSource` owns source-specific setup and cleanup; the engine owns format validation, frame boundaries, sequence numbering, and packet creation.

## Sources

- **Microphone:** AVAudioEngine input tap. This preserves the original live source and exercises platform capture.
- **Generated tone:** deterministic 440 Hz, 48 kHz mono Float32 samples, emitted in 480-frame blocks for five seconds by default.
- **Bundled mono WAV:** five-second 440 Hz, 48 kHz PCM16 input. AVAudioFile decodes it before it enters the common Float32 transmission pipeline. This is the reference run.
- **Bundled stereo WAV:** five-second stereo PCM16 with 440 Hz on the left and 880 Hz on the right. The UI can select it to inspect its decoded format; the current mono-only transmitter rejects it intentionally.
- **Imported audio file:** AVAudioFile decodes a user-selected audio file. It is accepted only if its decoded processing format matches the current 48 kHz mono Float32 contract.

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
| Encoded Relay packet bytes | 964,000 |
| Framed bytes submitted to Network.framework | 966,000 |
| Mac frames handed to AVAudioPlayerNode | 240,000 |

Control messages and ping/pong traffic add their own control bytes and packets. These are **expected counters from the fixture's frame count**, not a claim that a real-device baseline has already been measured. A missing packet, send failure, decode failure, or scheduling failure should be investigated rather than normalized away.

The stereo fixture is a format-inspection check in P4. Select **Bundled stereo fixture (format check)**; the UI should report that the source has two channels and the current pipeline rejects it. End-to-end stereo transmission and channel-order validation belong to P5.

## What P4 measures and what remains unmeasured

P3 reports provide packet and byte counts, application-level sequence discontinuities, RTT samples, send/decode failures, and Mac audio buffers/frames scheduled. Source reports add source ID, decoded sample rate, channel count, sample representation, file extension where applicable, source frame count, and duration. File paths and audio samples are not written to the report.

The current Mac player schedules received buffers directly. There is no bounded playout queue, explicit queue occupancy, underrun counter, or reliable measure of frames physically rendered. P6 will add queue-level measurements. CPU and memory still require Instruments. One-way end-to-end latency is not inferred from unsynchronized device clocks.

The repeatable fixture and expected packet counts establish an **accounting baseline**. Real-device audibility, latency, sustained performance, and run-to-run variation still require executing the procedure on an iPhone and Mac and saving the resulting reports.
