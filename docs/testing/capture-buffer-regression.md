# Capture buffer metadata regression

## Symptom and evidence

On 2026-11-11 the Core Audio tap reached its capture callback but sharing stopped
with “Audio capture fell behind or changed format.” That message conflated three
failure paths; it was not evidence of a permission denial.

A small AVFoundation experiment reproduced stale metadata:

1. Allocate a stereo Float32 buffer with capacity 4096 frames and length zero.
2. Fetch its mutable audio buffer list: byte count is zero on this SDK/runtime.
3. Set frameLength to 512: the previously fetched list still reports zero bytes.
4. Fetch the list again: the byte count is 4096 (512 × 2 × 4).

The capture callback fetched the destination list before setting frameLength,
then compared its old byte count with the incoming callback's byte count. It
therefore rejected valid audio, including the first buffer. This is a reproduced
local defect; physical playback still needs verification after the fix.

## Fix and boundaries

RelayCaptureBufferCopier validates whole frames and capacity, sets frameLength,
then fetches audioBufferList for the valid-frame byte counts. It validates all
channels before copying sample memory, without changing the list metadata.
It handles interleaved and planar input matching the negotiated tap format.
The HAL callback publishes a slot only after a successful copy. Empty callbacks
are skipped. A mismatch or excessive size remains a failure, not a silent drop.

Queue exhaustion, buffer-layout mismatch, and oversized callbacks now have
different messages. The callback publishes only a numeric failure code; the
conversion worker constructs the message. The existing bounded queue, capture
format, wire protocol and audio direction are unchanged.

## Regression workflow

Run from the repository root:

```sh
xcodebuild -workspace Relay.xcworkspace -scheme RelayMac \
  -destination 'platform=macOS,arch=arm64' test
```

The Mac scheme now includes the existing RelayMacTests target, whose test host
path is corrected to the actual Relay.app executable. These are platform tests:
AVAudioPCMBuffer behavior belongs in the Mac target, not platform-free RelayCore.

Tests verify exact copied samples on the first and reused slot at lengths 512,
128, 1024, 4096 and 1, in both stereo layouts. They also check empty callbacks,
oversized input, partial frames, nil sample memory, channel-count mismatch and
buffer-layout mismatch. No system-audio permission or paired phone is needed.

Validation on 2026-11-11: signed Mac build and all three test functions passed
(four executions including the two stereo-layout parameters), with zero failures
and zero skipped tests on the MacBook Air. The Xcode result bundle is
`Test-RelayMac-2026.11.11_19-06-07-+0530.xcresult` in local DerivedData.

Learning point: match tests to the failing boundary. Packet-codec tests cannot
catch stale AVFoundation metadata. Also avoid making one error message stand
for multiple diagnoses: it turns each device run into guesswork.

Apple references:
- [frameLength](https://developer.apple.com/documentation/avfaudio/avaudiopcmbuffer/framelength)
- [audioBufferList](https://developer.apple.com/documentation/avfaudio/avaudiobuffer/audiobufferlist)

## Physical acceptance still required

Reconnect the iPhone, select Share Mac Audio, and play a local clip. Verify that
sharing stays active and sound reaches the iPhone, then stop and restart sharing.
Follow the longer listening release gates before claiming smooth or production
ready playback. These buffer tests prove memory-copy correctness, not network
timing, speaker output, drift tolerance or capture permission behavior.
