# Mac system audio capture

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
