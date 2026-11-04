# P3 — Relay metrics and repeatable measurement

## Purpose

P3 adds endpoint-local measurements and a JSON report for each connected session. These measurements describe application and protocol behavior. They do not claim to measure physical Wi-Fi traffic or prove that audio was heard correctly.

## Counter definitions

| Report field | Definition |
|---|---|
| `sentAudioPayloadBytes` / `sentControlPayloadBytes` | Payload bytes belonging to sends whose Network.framework `contentProcessed` completion succeeded. |
| `sentEncodedPacketBytes` | Successful-send bytes after Relay packet encoding, including its packet header but excluding TCP framing. |
| `sentFramedBytes` | Successful-send bytes passed to Network.framework after Relay's four-byte stream prefix has been added. Includes control and audio traffic. |
| `receivedTransportBytes` | Raw byte count delivered by Network.framework to Relay's stream decoder. |
| `receivedAudioPackets` / `receivedControlPackets` | Complete Relay packets successfully decoded from those bytes. |
| `receivedAudioPayloadBytes` / `receivedControlPayloadBytes` | Payload bytes in successfully decoded packets. |
| `packetDecodeFailures` | Complete outer frames rejected by `RelayPacketCodec`. |
| `controlDecodeFailures` | Control payloads rejected by `RelayControlCodec`. |
| `sequenceDiscontinuities` | Audio sequence values different from the next expected value. Includes duplicate/stale values. |
| `missingAudioSequences` | Forward sequence numbers inferred to be absent. This is an application-level gap, not a TCP loss count. |
| `audioBuffersScheduled` / `audioFramesScheduled` | Buffers and PCM frames handed to `AVAudioPlayerNode`. They do not prove those frames reached the output device. |
| `audioScheduleFailures` | Received audio payloads that RelayAudioPlayer could not convert and schedule. |
| `roundTripTime*` | Matched ping/pong samples measured on the initiating endpoint's monotonic clock. Includes framework scheduling and peer processing as well as network time. |
| `sendFailures`, `receiveFailures`, `connectionFailures` | Failures reported by the respective Network.framework operations. |
| `durationSeconds` | Monotonic elapsed time since the endpoint marked the connection ready. |
| `*PerSecond` | Whole-session average: corresponding byte counter divided by `durationSeconds`; not an instantaneous rate. |

The iOS and Mac reports include a shared `peerSessionID` from the Hello Relay request so reports from both sides of one connection can be paired. Each report also records endpoint, app version/build, OS version, transport, and current prototype audio assumptions.

## Known measurement limits

- A successful `contentProcessed` callback means Network.framework processed the submitted content. It does not report physical link bytes or confirm peer decode.
- TCP's reliable ordered stream makes application sequence gaps unsuitable as a network-packet-loss metric. They indicate a discontinuity in Relay's own audio sequence.
- RTT is not one-way audio latency. Cross-device one-way timing requires synchronized clocks or a loopback measurement.
- `audioFramesScheduled` is not playback queue occupancy. Relay has no explicit bounded playout queue yet, so buffer occupancy and underruns remain unmeasured until P6 designs that queue.
- CPU and memory are not sampled in-app. Use Instruments for those measurements until a later automation phase defines a reliable collection path.
- Reports contain min, max, average, count, and timeout counts for RTT. Percentiles and rolling throughput are not yet collected.

## Repeatable workflow

1. Build and run the Mac app, then connect the iOS app to it on the same local network.
2. Confirm the Hello Relay exchange in the app logs. Leave the connection up for the same chosen test duration on each run; both endpoints exchange one-second ping/pong probes.
3. For the audio path, start iOS capture and use the same devices, network, route, and duration for each comparison run. Current microphone input is not a deterministic fixture; P4 will add generated/file input.
4. Tap **Save Metrics Report** on each connected app near the end of the run. Reports are written atomically into each app's Documents directory. Disconnecting also writes a final report automatically.
5. Pair the iOS and Mac JSON files by `context.peerSessionID`. Compare reports only when duration, app build, devices, OS versions, audio route, and network conditions match.
6. For protocol code changes, run `swift test --package-path RelayCore`. The metrics and sequence tests use fixed inputs and verify exact counters, JSON serialization, concurrency-safe aggregation, gaps, duplicates, and sequence wraparound.

To compare two saved reports from the same endpoint role, run:

```sh
swift run --package-path RelayCore relay-metrics-compare baseline.json current.json
```

The comparison tool rejects reports from different endpoint roles, warns when transport/audio/OS context differs, and prints counter deltas and rates. It intentionally does not decide that a change passes or fails: Relay has no agreed latency or reliability thresholds yet.

## P3 automated checks

```sh
swift test --package-path RelayCore
xcodebuild -workspace Relay.xcworkspace -scheme RelayIOS -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -workspace Relay.xcworkspace -scheme RelayMac -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

The deterministic unit tests validate accounting and report serialization. They do not simulate Wi-Fi performance. Hardware performance and audio quality still require the repeatable device procedure above; P4 will replace the microphone variable with an audio fixture.
