# Relay

Relay streams audio between an iPhone and a Mac on the same local network. It is a native Swift project with a shared protocol package and separate platform audio pipelines.

The first iPhone-to-Mac audio proof of concept was completed before this V1 roadmap work. The current branch preserves that working direction and adds repeatable testing, format negotiation, buffering, reverse-direction audio, discovery, and authenticated transport.

## V1 scope

- **iOS source:** microphone, bundled mono/stereo fixtures, generated tone, or a user-selected audio file.
- **Mac source:** bundled mono or stereo fixture sent to the iPhone for testing.
- **Audio formats:** Float32 little-endian interleaved PCM; 44.1 kHz or 48 kHz; mono or stereo.
- **Transport:** Bonjour discovery followed by TLS 1.2 PSK with a 256-bit key over TCP. Network.framework's PSK API does not support TLS 1.3.
- **Session:** Hello/ack protocol validation and negotiated stream formats.
- **Playback:** bounded fixed or adaptive buffers, with independent state and metrics for both directions.
- **Peer count:** one Mac host and one active iPhone peer at a time.

V1 does not capture unrestricted audio from other iOS apps, capture Mac system audio, run as an always-on background service, or connect devices over the internet. Simultaneous speaker-to-microphone operation has no echo cancellation.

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

1. Launch RelayMac. It creates a random pairing secret in the Mac Keychain and displays a grouped 64-character code.
2. Enter that code in RelayIOS and save it. The iPhone stores the same secret in its Keychain.
3. Use **Find Relay Mac**, select the Mac, and confirm the Relay hello exchange completes.
4. Start either audio direction. Run both together to check full-duplex behavior.
5. Use **Rotate Pairing Code** on the Mac to revoke the shared key. Enter the new code on the iPhone before reconnecting.

The pairing code is a secret. Share it only with the device being paired. Relay does not accept plaintext connections.

## Architecture and test docs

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
- `RelayMac` — Bonjour host, file-based test source, playback, and session UI.

The app protocol version is independent of the packet-envelope version. V1 currently requires control protocol version 4 and a matching TLS pairing secret on both peers.
