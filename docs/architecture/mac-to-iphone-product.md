# Relay: Mac audio on iPhone

The primary product journey is: pair a nearby iPhone, connect, start sharing Mac
system audio, and listen on the iPhone. Microphone streaming and WAV fixtures are
development diagnostics. The original iPhone-to-Mac proof of concept remains an
achieved milestone, but it did not implement this primary journey.

## Implementation boundaries

[ADR 0001](../decisions/0001-v1-core-audio-tap.md) locks the process tap for V1
and keeps the virtual output driver as a separate, frozen experiment.

Use a Core Audio process tap to capture permitted Mac system audio with user consent,
exclude Relay's own playback to avoid feedback, packetize 48 kHz stereo PCM, and
reuse the authenticated transport and format negotiation. The iPhone receives and
plays the stream. The private capture aggregate does not register a selectable output
device in macOS Sound settings. DRM-protected content may not be capturable.

**LOCKED product behavior:** the iPhone acts as wireless headphones. During
sharing, captured application audio must be silent on the Mac; stopping sharing
or losing the connection must restore local output. This corrects the earlier
mirroring-only interpretation of the product requirement.

**PROVISIONAL implementation:** the tap uses `mutedWhenTapped`, tying suppression
to active capture rather than changing the user's system volume. Relay's own
audio process remains excluded. This does not register a virtual Sound/MIDI output.
Verify local silence and restoration on actual devices; video lip-sync, protected
content and route changes remain **EXPERIMENTAL** acceptance work.

## Study sequence

1. Product contract: distinguish user outcome, capture API, and virtual device.
2. Playback correctness: preserve queue state and use playback-only iOS sessions.
3. Capture: integrate system audio, own start/stop/cancellation, bound sender work.
4. User experience: prioritize pairing, listening, clear errors and diagnostics.
5. Verification: package tests, platform builds, then physical-device acceptance.

Every change is committed on `scratch/relay-v1-roadmap` with study notes. Other
branches are preserved. Production readiness requires the device checklist in
the testing documentation; builds alone cannot certify smooth sound.

Reference: https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps
