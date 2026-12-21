# Relay

Relay aims to make your devices work together as one ecosystem, even when they run different operating systems.

The idea is to pair nearby devices once, then use them together for different tasks without repeating the setup for each feature.

**Audio sharing is the first use case.** The current prototypes run on iOS and macOS. On this branch, an iPhone sends microphone audio to a Mac over a local network. You still enter the Mac’s address manually.

## Choose a branch

| Branch | What you can try |
| --- | --- |
| `main` · this branch | Stream microphone audio from an iPhone to a Mac over TCP. |
| [`experimental/agent-led`](https://github.com/anasthottassery/relay/tree/experimental/agent-led) | Discover a nearby Mac, pair by QR code and listen to Mac audio on an iPhone. |

I build the shared protocol step by step on `main`. On the experimental branch, I use AI agents to explore alternative designs and test them on hardware.

Build both apps from the same branch because the two branches use different control protocols.

## Run the protocol tests

With a Swift 6.3 toolchain, run this from the repository root.

```sh
swift test --package-path RelayCore
```

The [tests](RelayCore/Tests/RelayCoreTests/RelayCoreTests.swift) cover packet encoding, partial reads, multiple frames in one read, invalid headers and the `hello` / `helloAck` exchange. You can run them without connecting an iPhone.

## Try the audio prototype

Use a Mac running macOS 26.2 or later, an iPhone running iOS 26.2 or later and Xcode with Swift 6.3 support.

> **Use a trusted test network and non-sensitive audio.** This branch uses plain TCP without encryption or peer authentication. The handshake checks protocol compatibility.

1. Open `Relay.xcworkspace` and select your signing team for device builds.
2. In [the iPhone view](RelayIOS/Relay/ContentView.swift), set the address passed to `transport.connect(to:)` to your Mac’s local IP address.
3. Run the `RelayMac` scheme on the Mac. It listens on TCP port 5001.
4. Run `RelayIOS` on the iPhone on the same network. Allow local network and microphone access when prompted.
5. Tap **Start Capture** and listen on the Mac. Headphones help prevent feedback. Tap **Stop Capture** to finish.

## How Relay reads a TCP stream

TCP can split one audio packet across reads or deliver several packets together. [RelayFramer](RelayCore/Sources/RelayCore/RelayFramer.swift) writes a four-byte length before each encoded packet. [RelayStreamDecoder](RelayCore/Sources/RelayCore/RelayStreamDecoder.swift) holds incomplete bytes until it has a full frame.

[RelayPacketCodec](RelayCore/Sources/RelayCore/RelayPacketCodec.swift) then reads the version, packet type, sequence number and payload length. This keeps the wire format independent of the audio capture and playback code.

## Licence

Relay is available under the [MIT License](LICENSE).
