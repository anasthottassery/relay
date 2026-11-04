# P6 — Bounded adaptive playback buffer

## Decision status

| Decision | Status | V1 contract |
|---|---|---|
| Buffer unit | **LOCKED** | Count PCM frames and derive duration from the negotiated sample rate. Packet count alone is not the occupancy unit. |
| Buffer ownership | **LOCKED** | RelayMac owns a bounded pending FIFO and counts frames scheduled into AVAudioPlayerNode. RelayCore owns the pure queue policy and adaptive controller. |
| Capacity behavior | **LOCKED** | Pending plus scheduled frames cannot exceed the configured maximum. When full, discard the oldest pending chunks first; if scheduled audio leaves no room, discard the incoming chunk. Record every discarded chunk and frame. |
| Occupancy definition | **LOCKED** | Pending application frames plus frames scheduled in AVAudioPlayerNode that have not reported `.dataRendered`. It is an upstream queue estimate; it excludes downstream mixer and output-device latency and does not prove what a person heard. |
| Stream completion | **LOCKED** | iOS sends `audioStreamEnded` with the audio-format offer's request ID after the final audio packet or when the user stops. Mac checks the ID and stops counting intentional end of stream as an underrun. |
| Initial controller settings | **PROVISIONAL** | 2 packet minimum, 4 packet initial target, 12 packet maximum; each Relay V1 packet represents 10 ms, so this is 20–120 ms with a 40 ms initial target. These are starting values, not measured performance results. |
| Adaptation policy | **EXPERIMENTAL** | One late packet does not change the target. Three consecutive intervals at least 1.5 times expected grow the target by one packet. An underrun grows it by two. After 200 intervals within ±20% of expected, with occupancy near target, reduce it by one packet. |
| Latency and reliability goals | **OPEN** | Final latency budget, acceptable underrun rate, route-specific settings, and thresholds require physical-device comparisons. |
| Arrival timing | **EXPERIMENTAL** | Intervals are measured when the app hands decoded Relay audio packets to the playback queue. TCP can batch data; these are application delivery intervals, not wire arrival times. |

## Ownership and flow

```text
NWConnection / Relay packet decode
              │
              ▼
       AudioPacketReceiver
              │ validate format and sequence
              ▼
 RelayAudioPlayer serial queue
   ┌──────────────────────────────┐
   │ observe packet interval      │
   │ enqueue within frame limit   │
   │ schedule up to target frames │
   │ track rendered completions   │
   └──────────────────────────────┘
              │
              ▼
       AVAudioPlayerNode
```

All queue, controller, and player-node state is serialized on a dedicated playback queue. The render completion callback only submits a small completion update to that queue. Metrics are recorded off the audio render path. P9 still needs Instruments review of callback behavior and allocation cost.

The pending queue has a maximum of `maximumTargetPackets × framesPerPacket`. The controller's target determines how many frames are scheduled ahead. A fixed run uses `adaptationEnabled: false` and a chosen `initialTargetPackets`; an adaptive run uses the same configuration with adaptation enabled. This makes fixed and adaptive runs comparable without changing the queue implementation.

## Metrics

Each endpoint reports the optional `playbackBuffer` group for its incoming stream in the P3 JSON metrics:

- current, minimum, maximum, and sample-average occupancy in frames;
- current target, target increases/decreases, and total adjustments;
- underruns, overflow chunks, and dropped frames;
- packet arrival interval count, total and maximum interval, and the controller's absolute-deviation EWMA estimate.

An underrun is counted only when a previously started active stream reaches a rendered completion with no pending or scheduled frames. Explicit end-of-stream is processed in TCP order and disables further underrun counting while the final scheduled audio drains. Overflow is not a TCP loss: Relay decoded the packet and then discarded audio at the bounded application queue. Relay sequence counters alone cannot reveal that local discard, so overflow has its own counters.

`AVAudioPlayerNode` completion uses `.dataRendered`; Apple's API describes this as the point when the player renders the buffer and distinguishes it from `.dataPlayedBack`, which includes downstream processing and output-device latency. Relay therefore measures upstream queued frames, not speaker presentation time. See [Apple's completion callback types](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/datarendered) and [`scheduleBuffer`](https://developer.apple.com/documentation/avfaudio/avaudioplayernode/schedulebuffer%28_%3Acompletioncallbacktype%3Acompletionhandler%3A%29).

## Verification limits

Core tests exercise bounds, FIFO overflow policy, target growth, target decrease, fixed mode, stream control-message encoding, metrics accounting, and compatibility with metrics reports that predate P6. They do not model audio hardware, TCP delivery timing, subjective interruptions, or device output latency.

The initial defaults remain provisional until the same fixed and adaptive source runs are collected on an iPhone and Mac. See [P6 — buffer evaluation procedure](../testing/p6-buffer-evaluation.md). P5's iOS-to-Mac audio path was already achieved; P7 now adds the Mac-to-iOS receiver. P6/P7 playback behavior still needs physical-device runs.
