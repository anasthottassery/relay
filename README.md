# Relay

Relay lets you listen to permitted Mac system audio on an iPhone on the same local network. It is a native Swift project with a shared protocol package and separate platform audio pipelines.

The first iPhone-to-Mac audio proof of concept was completed before this V1 roadmap work. The current branch preserves that working direction and adds repeatable testing, format negotiation, buffering, reverse-direction audio, discovery, and authenticated transport.

## V1 scope

- **iOS source:** microphone, bundled mono/stereo fixtures, generated tone, or a user-selected audio file.
- **Primary Mac source:** an audio-only Core Audio process tap, converted to 48 kHz stereo PCM. Bundled fixtures remain available in the source code for diagnostics.
- **Audio formats:** Float32 little-endian interleaved PCM; 44.1 kHz or 48 kHz; mono or stereo.
- **Transport:** Bonjour discovery, TLS 1.2 PSK control over TCP, and authenticated DTLS media over UDP for live Mac audio. Diagnostic sources retain TCP. Both paths use the paired 256-bit key.
- **Session:** Hello/ack protocol validation and negotiated stream formats.
- **Playback:** live Mac audio uses deadline-based playout and continuous clock correction; diagnostic sources retain fixed/adaptive buffering. Each direction owns its state and metrics.
- **Peer count:** one Mac host and one active iPhone peer at a time.

This branch is a development candidate, not a certified production release. It does not register a selectable virtual macOS output device, guarantee protected-content capture, run an always-on Mac service, or connect over the internet. The private audio tap suppresses captured applications' Mac output while sharing so the iPhone acts as wireless headphones. Local silence, restoration after stop/failure, and movie lip-sync require device evaluation. Simultaneous diagnostic speaker-to-microphone operation has no echo cancellation.

## Requirements

- Xcode with Swift 6.3 support.
- iOS 26.2 or later and macOS 26.2 or later.
- A Mac and iPhone on the same local network.
- Local Network permission on both apps; microphone permission on iOS when using the microphone source.

## Build and validate

From the repository root:

```sh
xcodebuild -list -workspace Relay.xcworkspace
bash scripts/validate.sh
```

The validation script runs the Swift package tests and builds both app schemes without requiring a signing certificate. Bonjour, Keychain pairing, microphones, audible playback, and sustained full-duplex behavior require a device run; a simulator build cannot certify those behaviors.

## Pair and connect

1. Launch RelayMac and expand **Pair an iPhone** to reveal its QR code.
2. Choose **Scan Mac QR Code** on iPhone, or paste/type the full code. The iPhone stores the secret in Keychain.
3. Select the Mac in **Nearby Macs** and wait for compatibility validation. Later sessions offer explicit reconnect to the last authenticated Mac.
4. Select **Share Mac Audio** on the Mac and grant macOS capture permission. Play a music file or video. Adjust listening volume on the iPhone. Use **Stop Sharing** to end capture.
5. Use **Reset Pairing** on the Mac to revoke the shared key. Enter the new code on the iPhone before reconnecting.

The pairing code is a secret. Share it only with the device being paired. Relay does not accept plaintext connections.

## Architecture and test docs

- [Corrected product contract and learning sequence](docs/architecture/mac-to-iphone-product.md)
- [System audio capture and concurrency](docs/architecture/system-audio-capture.md)
- [Listening interface and lifecycle](docs/architecture/listening-experience.md)
- [Playback session checks](docs/testing/listening-playback.md)
- [Audit fixes 5, 6, 8 and 9: changes, evidence and study order](docs/testing/audit-recovery-20261120.md)
- [Pairing and reconnect UX](docs/architecture/pairing-reconnect-ux.md)
- [Live media architecture](docs/architecture/audio-datagram-plan.md)

- [P5 audio format and negotiation](docs/architecture/p5-audio-format.md)
- [P6 adaptive playback](docs/architecture/p6-adaptive-playback.md)
- [P7 bidirectional audio](docs/architecture/p7-bidirectional-audio.md)
- [P8 discovery and connection lifecycle](docs/architecture/p8-device-discovery.md)
- [P9 security and hardening](docs/architecture/p9-security.md)
- [P3 metrics procedure](docs/testing/p3-metrics.md)
- [P7 bidirectional device test](docs/testing/p7-bidirectional-audio.md)
- [P8 discovery device test](docs/testing/p8-device-discovery.md)
- [P9 release verification](docs/testing/p9-release-verification.md)

## Project layout

- `RelayCore` — platform-independent packets, framing, PCM format, buffering, and metrics.
- `RelaySecurity` — pairing-code validation, Keychain storage, and TLS parameter construction.
- `RelayIOS` — iOS capture, playback, peer discovery, and session UI.
- `RelayMac` — Bonjour host, system audio capture, diagnostic file source, playback, and session UI.

The app protocol version is independent of the packet-envelope version. V1 currently requires control protocol version 6 and a matching pairing secret on both peers.
