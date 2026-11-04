# P5 — Audio format and stereo contract

## Decision status

| Decision | Status | V1 contract |
|---|---|---|
| Wire encoding | **LOCKED** | Linear PCM, Float32, little-endian, interleaved samples. |
| Channels | **LOCKED** | Mono or stereo L/R. The receiver never guesses channel order from payload length. |
| Sample rates | **PROVISIONAL** | Initial support is 44.1 kHz and 48 kHz. Confirm both on physical iOS/Mac devices before treating the set as final. Each audio payload represents 10 ms. |
| Packet metadata | **LOCKED** | Peers negotiate the complete format before audio; the selected format applies to the stream until a new offer is accepted. |
| Source conversion | **LOCKED** | Preserve source sample rate and channel count when supported; otherwise convert sample rate to the closest common supported rate. Keep channel count unchanged. Normalize sample representation and interleaving to the wire format. |
| More than two input channels | **OPEN** | Reject with a clear error in V1. Downmix policy and channel-layout support need a separate decision. |
| Converter behavior on real capture callbacks | **EXPERIMENTAL** | The AVAudioConverter path compiles and its format-selection rules are unit tested; conversion sample counts, routing, and callback timing still need device validation and Instruments. |
| Other codecs / integer wire PCM | **OPEN** | Not part of V1. |

## Relay V1 wire format

`RelayAudioFormat` carries:

- sample rate in hertz;
- channel count and explicit `mono` or `stereoLeftRight` layout;
- linear PCM encoding;
- Float32 sample representation and little-endian byte order;
- interleaving state;
- frames per audio packet.

The supported 10 ms combinations are:

| Sample rate | Mono frames / packet | Stereo frames / packet |
|---:|---:|---:|
| 44,100 Hz | 441 | 441 |
| 48,000 Hz | 480 | 480 |

The stereo packet stores samples in left, right order for each frame. A 48 kHz stereo full packet has 960 Float32 values and 3,840 payload bytes. A final packet may contain fewer complete frames. Its channel count and sample representation remain the negotiated values, and its frame count follows from its payload length.

## Negotiation flow

P5 introduced control-message protocol version 2; P6 advanced it to version 3 for explicit stream completion, and P7 advances it to version 4 for bidirectional stream initiation. The outer Relay packet envelope remains version 1; audio payloads do not gain an inline header.

1. iOS sends `hello` with its supported format list.
2. Mac returns `helloAck` with its supported format list.
3. After the user selects a source, iOS reads its source format and selects a Mac-supported format. It preserves the sample rate when supported and preserves mono/stereo channel count.
4. iOS sends `audioFormatOffer` with that complete format.
5. Mac verifies that the offer is valid and appears in both peers' capabilities, creates the matching playback path, resets stream sequence tracking, and returns `audioFormatAccepted`. If setup fails or the format is unsupported, it returns `audioFormatRejected` with a reason.
6. iOS starts capture or file playback only after the matching acceptance. Both endpoints then interpret audio payloads using that exact format. The offer's `requestID` identifies this one active stream for its matching `audioStreamEnded` message.

No audio packet is sent before acceptance. TCP ordering ensures a later format offer follows all previously sent audio bytes on the same connection. Accepting a new offer starts a new audio stream sequence.

Control protocol versions 1 through 3 cannot express the current full-duplex behavior. Both apps must use the same protocol version and be updated together.

## Conversion boundary

The source adapter continues to produce AVAudioPCMBuffer values. iOS uses `AVAudioConverter` to convert the source buffer into the accepted wire format. An exact 44.1/48 kHz mono/stereo source keeps its rate and channel count; conversion handles representation or interleaving differences. An unsupported sample rate converts to the closest supported rate with the same channel count. Inputs with more than two channels are rejected instead of implicitly mixed.

RelayCore owns the platform-independent `RelayPCMFrameizer`. It accepts already interleaved Float32 samples, accumulates whole audio frames, emits fixed-duration 10 ms payloads, and encodes sample bits as little-endian bytes. The iOS `PCMFrameizer` adapts and validates AVFoundation buffers at that boundary. Mac validates payload size against the negotiated channel count and schedules a buffer with the matching sample rate and layout.

Apple's `AVAudioConverter` API accepts an input callback and reports output status; `AVAudioFormat` describes sample rate, channel count, representation, and interleaving. See [Apple's AVAudioConverter conversion API](https://developer.apple.com/documentation/avfaudio/avaudioconverter/convert%28to%3Aerror%3Awithinputfrom%3A%29) and [AVAudioFormat](https://developer.apple.com/documentation/avfaudio/avaudioformat/).

## Verification

Automated RelayCore tests cover format validation, JSON round trips, exact-rate preservation, fallback selection, unsupported channel rejection, little-endian Float32 serialization, stereo left/right order, packet boundaries, and final partial frames.

The real-device check should run the bundled mono and stereo fixtures on the same iPhone, Mac, network, and output route. Confirm the accepted wire format in the iOS status and both JSON reports. For stereo, listen for distinct left/right tones or route to known left/right outputs; packet counts alone cannot prove channel order at the speaker.

For a five-second 48 kHz fixture, mono expects 500 packets and 960,000 payload bytes. Stereo expects 500 packets and 1,920,000 payload bytes. These are derived expected counts, not real-device measurement results.

## Limits carried into later phases

- P6 adds a bounded frame-based playout queue, adaptive target, occupancy/underrun measurements, and explicit stream completion. See [P6 — adaptive playback buffer](p6-adaptive-playback.md).
- Audio conversion currently runs on the source callback path. P9 must move expensive conversion, allocation, and network sends away from real-time callbacks and verify the result with Instruments.
- There is one negotiated iOS-to-Mac audio stream. P7 adds independent streams and simultaneous full-duplex audio.
- The format policy has not yet been validated on physical devices. Simulator builds do not establish capture routing, stereo output, or audible quality.
