# Mac system audio capture

## Current source: audio-only Core Audio tap

The ScreenCaptureKit implementation below is historical and has been superseded.
The failed device run produced 241 audio packets, six underruns, 75 dropped
playback chunks, and a maximum receive interval of 298.86 ms. There were no decode
errors or missing sequence numbers. This proves timing disruption, not its entire
cause. A 120 ms receiver cannot absorb a 299 ms arrival gap.

Relay now creates a private stereo process tap excluding its own audio process,
then a private aggregate with that tap as input. No screen stream is created.
`NSAudioCaptureUsageDescription` explains system-audio access. This is an input
capture graph, not a virtual output driver exposed in Audio MIDI Setup.

The tap uses `mutedWhenTapped` for the wireless-headphone product behavior:
captured applications stop playing locally while the aggregate reads the tap.
The same teardown used by Stop, capture errors and disconnect releases that
suppression. Relay does not change or save the Mac's volume or selected output.
Device acceptance must check normal stop, failure, disconnect and app termination
restore Mac audio. The earlier `.unmuted` implementation mirrored sound and did
not meet the user's requirement.

Reference: https://developer.apple.com/documentation/coreaudio/catapmutebehavior

The Mac target enables Audio Input resource access in Debug and Release so its
signed hardened/sandboxed binary declares the audio-input entitlement. This is
an app capability, not a bypass of the user's System Audio Recording consent.
Inspect the signed app with `codesign -d --entitlements :- <app-path>` after
building; a plist usage message alone is not a capability declaration.

The HAL callback copies into 16 preallocated slots of up to 4096 frames. A single
producer and a single consumer use acquire/release atomic indices to transfer
ownership. Overflow fails explicitly. Conversion and packet creation run on a
worker queue, which directly admits batches to the stream's bounded sender. The tap's
actual format determines the converter input; wire PCM remains 48 kHz stereo.

Live capture delivery does not dispatch through MainActor. Its Sendable sink
captures the particular stream's thread-safe datagram sender; UI and stream
lifecycle remain on MainActor. The sender drains its bounded queue as local sends
complete. See [capture delivery](../testing/capture-worker-delivery.md) for the
regression that blocks MainActor while conversion and delivery continue, and
[datagram backpressure](../testing/media-sender-batches.md) for queue limits.
Brief scheduling contention is not treated as evidence of weak Wi-Fi.

Stop is idempotent: mark stopped, stop IO, destroy IOProc, drain the conversion
worker, destroy aggregate, destroy tap. Partial startup failures follow the same
cleanup. This removes the duplicate SCStream shutdown that caused error -3808.
The callback is bounded, but Swift/AVFoundation callback overhead still requires
profiling; no claim of measured real-time performance follows from code inspection.

Study: APIs should fit the product boundary. A screen-oriented capture graph was
unnecessary for this audio-only product. A virtual output driver would be another
architecture with additional installation and lifecycle obligations.

Reference: https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps

## Separate virtual output experiment

[Relay Output](virtual-output-prototype.md) is an isolated driver and diagnostic
reader. The [test guide](../../tools/RelayVirtualOutput/README.md) separates
offline checks from system installation and live routing. No app selects the
experimental output or falls back to it.

## Historical ScreenCaptureKit attempt

ScreenCaptureKit supplies permitted system audio after macOS capture consent.
Only audio output is registered; no images are encoded, stored, or transmitted.
Relay excludes its own process to avoid capturing its diagnostic receiver.

The source requests 48 kHz stereo and validates/converts the actual sample format
using AVAudioConverter. RelayPCMFrameizer preserves samples across callback
boundaries and emits 480-frame packets. A serial capture queue owns conversion
and packetization. MainActor owns stream lifecycle and transport state.

Only one captured packet batch may await the transport queue. At most 12 audio
sends may await local processing completion. Overload stops sharing or closes
the connection with an actionable error; these caps do not measure physical
network latency. TCP may still buffer beyond local send completion.

Cancellation is checked after permission and start awaits. Stream request IDs
reject stale callbacks. A fresh source starts its sequence at zero. Stop and
disconnect dispose of the source, and failed permission leaves Start available.

Study: immutable RelayPacket now conforms to Sendable for the queue boundary.
Permission failure is a user-visible state, not an invitation to bypass consent.
The iPhone's negotiated format remains the authority for payload validation.

Validation: build both targets and run shared package tests. Physical acceptance:
play a normal music file, a browser video, and a movie; check stereo channels,
pause/resume, stop during permission prompt, denial then retry, Wi-Fi loss,
disconnect/reconnect, and 30-minute playback. Inspect underruns and RTT reports.
Protected content, independent device-clock drift, and lip-sync remain device
evaluation gates. Capture does not create a macOS virtual output device.

References:
- https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos
- https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/capturesaudio
