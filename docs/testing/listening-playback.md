# Listening playback: first correctness slice

The primary iPhone role is playback. A playback-only session now uses `.playback`
instead of activating `.playAndRecord`. This supports listening with the silent
switch enabled and avoids configuring a microphone route for a listener. Capture
still upgrades the shared session while the diagnostic microphone source is used.

Study: a shared platform resource needs ownership rules. Counts describe who owns
the session; category describes the capability those owners need. Releasing the
last capture lease restores the playback category when a listener remains.

Device checks: connect and listen with silent switch on/off, use headphones,
start/stop microphone diagnostics during playback, and verify final stop releases
the session. Category changes and route changes need physical-device validation.
This change alone is not evidence that all audible breakups are fixed.
