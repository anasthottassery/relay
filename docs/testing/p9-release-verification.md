# P9 — Release verification procedure

## Automated checks

Run `bash scripts/validate.sh`. CI runs the same command on an Xcode 27 macOS runner. This validates:

- RelayCore protocol, framing, format negotiation, metrics, and playback-buffer tests.
- RelaySecurity pairing-code parsing, TLS-parameter validation, and matching/mismatched TLS-PSK loopback handshake tests.
- iOS Simulator and macOS app compilation without code signing.

## Secure pairing and transport

1. Launch RelayMac with a clean Keychain and confirm it displays a 64-hex-character pairing code.
2. Save the code in RelayIOS. Confirm the iPhone shows paired state after closing and relaunching the app.
3. Connect and confirm TLS 1.2 PSK completes before the Relay hello/ack exchange.
4. Forget the iPhone pairing and attempt to connect. The app must require pairing and must not fall back to plaintext.
5. Enter an incorrect code and try to connect. The TLS handshake must not reach ready before a Relay session becomes active.
6. Pair correctly, connect, then rotate the code on the Mac. Confirm the session closes and the old iPhone secret no longer connects.
7. Enter the new code and reconnect.
8. Inspect logs and metric reports. Confirm they contain no pairing secret or raw audio.

## Reliability and audio

1. Test Mac-to-iPhone and iPhone-to-Mac independently with mono and stereo fixtures.
2. Run both directions simultaneously for at least 30 minutes. Save endpoint reports before and after the run.
3. Stop one direction while the other is active; verify the remaining stream continues.
4. Disconnect either device, change Wi-Fi, then rediscover and reconnect.
5. Test microphone permission denial, Local Network permission denial, and an audio route change.
6. Compare buffer underruns, occupancy, throughput, RTT, CPU, and memory against earlier baseline runs.
7. Repeat on a second supported iPhone/Mac combination before calling the release procedure repeatable.

## Evidence to retain

For each run, save device and OS versions, app commit/build, pairing and permission state, stream formats/directions, duration, exported endpoint metrics, observed audio behavior, and failure/recovery results. Keep hardware-dependent results separate from CI results.

## Release decision

Do not call Relay V1 production-ready until pairing and transport checks pass, the full-duplex sustained run has no unresolved stream isolation or memory-growth issue, and known limitations are included in release notes. CI success alone is not sufficient evidence for real-time audio quality.
