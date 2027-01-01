# Relay

Relay aims to make your devices work together as one ecosystem, even when they run different operating systems.

The idea is to pair nearby devices once, then use them together for different tasks without repeating the setup for each feature.

## First use case · Audio sharing

The current prototype runs on iOS and macOS. Pair your iPhone with a Mac on the same local network, then listen to the Mac’s audio through the phone. The next time you use Relay, you can reconnect without scanning the QR code again.

**Experimental build.** On 2.4 GHz Wi-Fi, dialogue can sound in sync while parts of words still drop out. In a [device test and offline replay](docs/testing/packet-spacing.md#4-physical-run-on-24-ghz-31-december-2026), uneven arrival times caused missed deadlines even when every selected fragment arrived. Reliable playback across networks remains an open issue. In a [channel 1 → 11 → 1 comparison](docs/testing/channel-comparison.md#5-return-to-channel-1-and-engineering-decision), the listener heard frequent breaks on both channels with the same playback settings.

## About this branch

This is `experimental/agent-led`. I use AI agents to prototype changes to device discovery, pairing, transport and playback. I check the results with automated tests and listening sessions on real devices.

On the [`main` branch](https://github.com/anasthottassery/relay/tree/main), I build the shared protocol step by step. Its first demo sends iPhone microphone audio to a Mac.

Build both apps from the same branch. The experimental apps currently use [control protocol version 7](RelayCore/Sources/RelayCore/RelayControlMessage.swift).

## Build and test

Use Xcode with Swift 6.3 support. The app targets require macOS 26.2 or later and iOS 26.2 or later.

```sh
bash scripts/validate.sh
```

The [validation script](scripts/validate.sh) runs the Swift package tests and builds the Mac app and the iPhone simulator target without code signing. To try audio, open `Relay.xcworkspace`, configure signing for your devices, and run `RelayMac` and `RelayIOS` on a Mac and an iPhone.

## Listen on your iPhone

1. Connect both devices to the same local network. Open Relay on both and grant local network access when prompted.
2. Right-click the Relay icon in the Mac menu bar and choose **Pair an iPhone…**.
3. On the iPhone, tap **+** and scan the QR code. If the Mac appears in **Devices** without connecting, tap **Connect**. Keep the pairing code private.
4. Choose **Share Mac Audio** on the Mac. Allow system audio capture if prompted. Play a local audio file and adjust the volume on the iPhone.
5. Choose **Stop Sharing** in the Mac window and check that sound returns to the Mac. While connected, clicking the menu-bar icon controls listening. Right-click to open the menu.

During sharing, Relay asks macOS to mute the captured apps locally. It supports one active iPhone at a time. It does not add an output device to macOS Sound settings. Protected content may be unavailable.

If a blue laptop appears beside Relay’s Mac icon, see [how to hide the mirrored Live Activity while keeping iPhone controls](docs/architecture/ios-live-activity.md#mac-menu-bar-mirroring).

To revoke a pairing, choose **Reset Pairing…** on the Mac. All previously paired iPhones will need the new code.

## Playback settings

On the iPhone, open **⋯ → Settings** before starting a test.

- **Video sync** prioritizes keeping dialogue close to the picture. **Fewer gaps** gives late audio more time to arrive, which can add delay. Changes take effect the next time sharing starts.
- **Compact Wi-Fi audio** sends 16-bit stereo with a compatible Mac. Turn it off for 32-bit precision. Reconnect after changing this setting. The [lossless channel-copy experiment](docs/testing/video-sync-dropouts.md#10-test-lossless-channel-copying-on-24-ghz-30-december-2026) is separate and off in a normal launch.

To compare networks, keep the clip, playback settings and iPhone output the same. Check whether words drop out and whether speech leads or trails the picture. Changing headphones or the playback preset mid-test makes the results harder to interpret.

## How audio travels

| Stage | Implementation |
| --- | --- |
| Capture | A [Core Audio process tap](docs/architecture/system-audio-capture.md) captures Mac audio and converts it to 48 kHz stereo PCM. |
| Discovery and pairing | Bonjour locates nearby devices. [Pairing](docs/architecture/device-identity-pairing.md) establishes a shared key. |
| Transport | Control messages use TLS over TCP. [Live Mac audio](docs/architecture/audio-datagram-plan.md) uses DTLS over UDP. Diagnostic streams use TCP. |
| Playback | The iPhone schedules audio against playback deadlines and [corrects clock drift](docs/architecture/clock-discipline.md). |

## Reproduce a playback experiment

Can a small playback queue still contain old audio? Run this test from the repository root.

```sh
swift test --package-path RelayCore --filter RelayPlayoutAgeTests
```

In a [controlled simulation](docs/testing/5ghz-playout-age.md), two streams delivered packets on the same schedule. When the simulation skipped older packets to catch up, peak playback age was 90 ms, with gaps in the audio. When it delivered every packet in order, the simulated backlog pushed peak playback age to 5.3 seconds.

These figures come from a simulated clock. To check real devices, use the [flash and click clip](docs/testing/lip-sync-fixture.md) to measure audio against video. To investigate dropouts, [pair the Mac and iPhone reports](docs/testing/transport-timing.md#4-repeat-the-physical-measurement) from the same stream.

```sh
swift run --package-path RelayCore relay-metrics-compare --media-timing phone.json mac.json
```

Replace the filenames with your local exports. The tool compares the spacing of audio and small return messages in both directions. It cannot measure one-way latency or identify the exact wireless hop responsible for a gap. Keep raw reports out of Git.

To separate [freshness checks and playback recovery](docs/testing/freshness-recovery.md) from the preceding wait for audio, use a matched pair with receiver grants. The report separates paused rejections and incomplete probes. Measuring ordinary returns requires a Debug iPhone build with return timing enabled.

```sh
swift run --package-path RelayCore relay-metrics-compare --freshness phone.json mac.json
```

To [follow individual missed packets](docs/testing/missed-packets.md), use matching Debug builds with **Video sync**, stop sharing and export both reports. The command writes a tab-separated table and prints a coverage summary. The Mac input can also be Relay’s numbered log entries in NDJSON.

```sh
swift run --package-path RelayCore relay-metrics-compare --packet-journeys phone.json mac.json > missed.tsv
```

Use [`--isolate-delivery`](docs/testing/delivery-isolation.md) on a matched pair to check whether each receiving worker still made progress during long gaps in either direction. It also shows active audio settings per completed iPhone playback interval in recent Debug builds. Use `--grant-delivery` to compare returning grant bursts with the recorded freshness limit. The [speaker test](docs/testing/delivery-isolation.md#4-physical-speaker-check-on-1-january-2027) explains what the Mac interface timestamps and the replay can establish.

To investigate [delivery batching](docs/testing/delivery-batching.md), run `--delivery-batches` on the same pair. It compares the first 20 ms of returning iPhone callbacks with their original Mac submission spacing.

For matching Debug builds with **Video sync** and **Compact Wi-Fi audio**, replay the same complete packets twice using the [recorded timing](docs/testing/packet-spacing.md#3-replay-identical-fragments-with-two-schedules) from each device.

```sh
swift run --package-path RelayCore relay-metrics-compare --replay-spacing phone.json mac.json
```

This uses synthetic samples and plays no audio. Compare the deadline misses under each schedule. The timing trace covers only the first 8,192 events per device. The [earlier investigation](docs/testing/delivery-gaps-20261230.md) explains how freshness checks can extend an interruption.

To test how much faster processing could help **after packets start arriving again**, use the [receive scheduling replay](docs/testing/receive-scheduling.md#3-replay-a-faster-burst-against-the-original-deadlines).

```sh
swift run --package-path RelayCore relay-metrics-compare --replay-scheduling phone.json mac.json
```

In [two 2.4 GHz trials](docs/testing/receive-scheduling.md#5-two-physical-runs-on-24-ghz), asking for the next message earlier left frequent audible breaks. On the normal trace, even processing the first 5 ms of each returning burst instantly made only 1–4 additional packets available by their original deadlines out of 2,502. Relay keeps the normal receive order and existing audio settings.

<details>
<summary>More engineering notes</summary>

- [Mac-to-iPhone design goals](docs/architecture/mac-to-iphone-product.md)
- [Why the Mac app uses a process tap](docs/decisions/0001-v1-core-audio-tap.md)
- [Audio formats and negotiation](docs/architecture/p5-audio-format.md)
- [Adaptive buffering](docs/architecture/p6-adaptive-playback.md)
- [Partial audio recovery](docs/architecture/partial-pcm-playout.md)
- [Bidirectional audio](docs/architecture/p7-bidirectional-audio.md) and [device checks](docs/testing/p7-bidirectional-audio.md)
- [Discovery and connection lifecycle](docs/architecture/p8-device-discovery.md) and [device checks](docs/testing/p8-device-discovery.md)
- [Pairing and reconnect behaviour](docs/architecture/pairing-reconnect-ux.md)
- [Security design](docs/architecture/p9-security.md) and [release checks](docs/testing/p9-release-verification.md)
- [Listening lifecycle](docs/architecture/listening-experience.md) and [earlier test findings](docs/testing/audit-recovery-20261120.md)
- [Playback checklist](docs/testing/listening-playback.md) and [metrics collection](docs/testing/p3-metrics.md)

</details>

## Licence

Relay is available under the [MIT License](LICENSE). The virtual output prototype includes [Apple’s sample code notice](tools/RelayVirtualOutput/APPLE-SAMPLE-LICENSE.txt).
