# Pause, suspension and network failures

## Device evidence — 2026-11-19

The user confirmed Lock Screen Resume works after the audio-intent change, then
reported errors -65569 and 53 after repeated pause/resume and confirmed actual
audio/session loss. The SDK defines these as Bonjour DefunctConnection and POSIX
ECONNABORTED respectively. Neither number identifies the underlying cause alone.

Collected iPhone run `351CAE4A-2CEC-440C-B035-632C5AB8F7D7` includes 7,546 received
audio packets, 6,931 intentionally discarded while paused, one receive failure
in the final snapshot and a maximum datagram callback interval of 19.46 seconds.
That interval spans pause/resume; do not call it a 19-second Wi-Fi delay or audible
dropout. The old report lacks foreground/background and pause state at failure,
so it cannot distinguish OS suspension from another abort cause.

## Corrections and limits

- Browse only when the app is active and not connected. Connected playback does
  not need an ongoing Bonjour browse, and locking the phone must stop discovery
  without stopping audio or its authenticated transport.
- Recreate a defunct browser with 1/2/4-second bounded consecutive retries while
  discovery is requested. Cancel retries when leaving the connection UI state.
- Record failure detail, playback phase, pause reason, interruption state and app
  lifecycle state before teardown. Explicitly cancel the failed control connection
  after dropping ownership so callbacks from it cannot affect a later session.
- Actual aborted TLS/DTLS sessions still require reconnection/renegotiation. This
  change does not claim to repair a defunct socket or prevent iOS suspension.
  Automatic restoration of an explicitly paused stream remains OPEN; it must not
  resume Mac sources or start capture merely because the app becomes active.

## Device acceptance

Compare short locked pauses and pauses over 90 seconds on 5 GHz. Verify that
discovery stops on lock/connection and returns on foreground disconnection; retry
Resume without opening the app. After a failure collect the auto-saved report and
use the new termination context to decide the recovery transition. Keep call
interruptions and manual pauses separate. Do not play silent audio to defeat
background suspension.

Validation: the iPhone test suite passed after these changes, and both endpoint
builds are checked before installation. These tests do not simulate iOS process
suspension or prove that a physical TLS/DTLS connection survives a locked pause.
Implementation label: `pause-network-helper-20261119`.

References:
- [Apple mDNSResponder error definitions](https://github.com/apple-oss-distributions/mDNSResponder/blob/main/mDNSShared/dns_sd.h)
- [Apple background execution sequence](https://developer.apple.com/documentation/uikit/about-the-background-execution-sequence)
