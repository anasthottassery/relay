# P7 — Bidirectional audio streams

## Decision status

| Decision | Status | V1 contract |
|---|---|---|
| Transport connection | **LOCKED** | One TLS 1.2 PSK-protected bidirectional TCP connection carries control messages and audio packets in both directions. Relay framing keeps each application packet distinct. See P9 for the security trade-offs and platform constraint. |
| Stream ownership | **LOCKED** | iOS→Mac and Mac→iOS have independent negotiated formats, request IDs, sequence numbers, receivers, playback queues, and end-of-stream handling. A change or failure in one direction must not reset the other. |
| Stream identity | **LOCKED** | The `audioFormatOffer` request ID identifies one stream in the offer's direction. Its matching acceptance/rejection/end message uses the same ID. Audio sequence numbers restart at zero for each direction's stream. |
| Initial Mac source | **LOCKED** | The Mac sends bundled mono or stereo WAV fixtures, converted to the accepted Float32 interleaved format. System-audio capture is outside this phase. |
| iOS playback | **LOCKED** | Mac→iOS audio uses a platform-owned AVAudioEngine/AVAudioPlayerNode receiver and the P6 bounded queue/controller. The iOS audio-session coordinator keeps `.playAndRecord` active while either capture or playback has a lease. |
| iOS system-audio capture | **OPEN / out of V1 scope** | iOS must not assume it can capture unrestricted audio from other apps. Use the microphone, generated tones, or audio files permitted by the app. |
| Mac system-audio capture | **OPEN** | The initial Mac sender is a fixture source. Choose and design system-audio capture separately after fixture-based streaming is verified. |
| Echo handling | **OPEN** | Full-duplex speaker-to-microphone echo behavior and any cancellation policy need device testing. Use headphones for initial simultaneous tests. |
| Control protocol version | **LOCKED** | P7 advances the control protocol to v4 for bidirectional stream initiation. P6 v3 peers reject the version; use matching P7 app builds. The outer packet envelope remains v1. |

## Per-direction topology

```text
iOS capture / file / generated source
       │ format offer + stream request ID
       ▼
Mac receiver → bounded queue → Mac speaker

Mac bundled WAV fixture
       │ independent format offer + stream request ID
       ▼
iOS receiver → bounded queue → iPhone output route
```

The control channel is shared. The audio state is not. Mac's `AudioPacketReceiver` owns only incoming iOS audio. iOS's `RelayIOSAudioPacketReceiver` owns only incoming Mac audio. Each receiver has its own sequence tracker and playback instance. The sender's stream ends only when the matching `audioStreamEnded` message arrives or the TCP session closes.

Both directions may negotiate different formats at the same time. Each offer is checked against the peer capability list from Hello Relay and the local V1 capability list. A receiver prepares its playback engine before it sends acceptance; the sender starts emitting audio only after receiving that matching acceptance.

The iOS audio-session coordinator uses client leases: stopping the microphone releases capture's lease but does not deactivate playback while the Mac stream is still playing, and ending playback does not deactivate the session while capture continues. This supports simultaneous microphone input and Mac playback without making one pipeline own the shared session lifetime.

## Sources and supported limits

- iPhone→Mac retains the P4 sources: microphone, generated tone, bundled mono/stereo fixtures, or imported file.
- Mac→iPhone initially uses the bundled 5-second mono or distinct-left/right stereo fixture. The Mac converts it to the negotiated wire format before packetizing.
- Both directions use P5's mono/stereo Float32 little-endian format and P6's frame-based bounded playback buffer.
- Relay V1 supports one incoming and one outgoing stream per endpoint. It does not multiplex several independent sources in one direction.
- No claim is made about physical-device channel routing, audio quality, simultaneous capture/playback, or latency until the device procedure is run.

## Metrics

Each report describes an endpoint (`iosEndpoint` or `macEndpoint`) rather than the old one-way sender/receiver role. Legacy JSON values remain readable and compare as their corresponding device role. `sentAudioPackets` and `receivedAudioPackets` cover both directions at that endpoint. The optional `playbackBuffer` group describes the one incoming stream for that endpoint. Reports also include the last send and receive formats in separate context fields.

The metrics comparison tool compares old and new endpoint names by device role and displays sent/received packet deltas plus P6 occupancy, target, underrun, and overflow values when both reports contain them.

## Verification limits

Core tests verify that two distinct stream request IDs survive framing and control decoding independently, and that legacy/new metrics endpoint names map to the same device roles. Simulator builds validate platform code and project membership. End-to-end audio, the iOS audio-session lease behavior, physical stereo channel order, simultaneous playback/capture, and disconnect recovery still require an iPhone and Mac run.

See [P7 — bidirectional audio test procedure](../testing/p7-bidirectional-audio.md). P7's definition of done is not complete until each direction works alone and both work together on devices under sustained tests.
