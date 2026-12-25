# First sound on the iPhone speaker

## Why measure through the renderer?

The previous [network timing test](../architecture/video-playback-priority.md)
ends at the player handoff. The renderer still needs enough PCM for its
first request. A 1,024-frame callback at 48 kHz is about 21.33 ms. The old
player rounded this to three 480-frame packets, added three safety packets
and 32 interpolation frames. A target of 2,912 frames needs **seven** whole
packets before the renderer can start. Every later deadline inherits that
head start, so the user can hear a constant offset even without a backlog.

## Decision

For **Video sync**, the minimum is two packets plus 32 interpolation frames.
Cover the observed callback and another one and a half packets for delivery
and worker scheduling, plus interpolation. Use the larger of these values.
Keep the 24-packet capacity, one producer, one consumer and existing clock
correction. **Fewer gaps** preserves the earlier formula and larger targets.

A new video playback session requests a 5 ms I/O buffer before activation.
Do not retune a shared session already leased by another owner. Restore the
previous preference on failed activation or after the final release. A failed
preference request does not prevent playback. Read the actual duration after
activation as described by [Apple's audio session guidance](https://developer.apple.com/library/archive/qa/qa1631/_index.html).
Shorter callbacks may cost more power. A smaller reserve also leaves less
room for scheduling stalls.

## Repeatable test

Run `swift test --package-path RelayCore --filter RelaySpeakerOnsetTests`.
Generate 48 kHz PCM. Start the 5 ms network worker and the render clock at
time zero. Measure the gap from the first full packet to the first callback
returning samples. This controlled setup fixes the callback phase. It omits
capture, initial packet delivery, speaker hardware and the display.

| Mode | Callback frames | Render target frames | Frames at first read | First read |
| --- | ---: | ---: | ---: | ---: |
| Fewer gaps | 1,024 | 2,912 | 3,360 | 149.3 ms |
| Video sync | 1,024 | 1,776 | 1,920 | 64.0 ms |
| Video sync | 256 | 1,008 | 1,440 | 53.3 ms |

Four further 25-second runs mixed 10 and 20 ms delivery batches, a 1 ms
worker perturbation and ±1,000 ppm render clock drift at both callback sizes.
All four had zero concealments, overflows or underruns. That covers modest
jitter. It does not reproduce the large Wi-Fi stalls seen on the actual phone.

## Physical acceptance

In Relay on the iPhone, open Settings and choose **Video sync** under
Playback priority. Begin a new sharing session. Play the [reference movie](lip-sync-fixture.md)
and compare the first and last markers and dialogue. Repeat with **Fewer
gaps** after stopping and starting sharing. Keep both devices in place.
Check the report for `speaker-onset-v1`, `playbackPriority`,
`sessionOutputType`, `sessionIOBufferMilliseconds`, `renderFirstPrimeFrames`,
`assemblyToPlayout` and underruns. The reported session output latency is
route-specific. Do not sum overlapping estimates and call the result a
measured lip-sync offset.
