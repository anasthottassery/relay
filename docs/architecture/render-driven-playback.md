# Live audio pulled by the render clock

Status: **EXPERIMENTAL implementation** on the scratch branch; physical screen-off
listening remains a release gate. The earlier iPhone-to-Mac proof of concept is
still achieved, and the Mac-to-iPhone DTLS path improved awake listening.

## Why the previous correction was insufficient

The user reported unchanged screen-off breakup after the hardware-budget build.
Report `A774EA37-DAE1-4E4D-9BA2-FFD5E1EA912A` contains 93 identical hardware-duration
observations of 21.333 ms. Its scheduling target increased from 40 to 50 ms, but it
still dropped 342 playback chunks. Processed render-completion callbacks were up
to 163.93 ms apart. The run lasted 33.96 seconds with about 23.5 seconds of media;
it does not establish a long-duration baseline.

This disproves the presumed hardware-duration change in that run. It exposes the
remaining dependency: AVAudioPlayerNode scheduling capacity is reclaimed through
asynchronous completion callbacks. Those callbacks and their worker processing
are not a hardware clock. A delayed callback can stall replenishment even while
the network deadline worker continues producing audio. The measurements do not
distinguish framework callback delivery from dispatch delay.

There are also network gaps: 73 concealed packets, 28 late packets, 51 expired
reassemblies and a maximum complete-packet arrival gap of 366.50 ms. A renderer
change cannot reconstruct that missing sound. Keep those counters separate from
local playback overflow and underruns.

## Contract and ownership

**LOCKED:** the real-time callback must never allocate, wait on locks, dispatch
work, log, access network state or call the metrics collector. The engine owns
the playback clock. A bounded PCM buffer separates the worker from rendering.

**EXPERIMENTAL:** live DTLS output uses AVAudioSourceNode instead of completion-led
AVAudioPlayerNode scheduling. TCP fixtures retain their existing player so the
change remains scoped to the product's live listening path.

`RelayPCMRenderRing` in RelayCore owns only interleaved Float32 storage and pure
copy/zero-fill rules. It has one producer and one consumer. The producer publishes
written frames with release semantics; the consumer acquires that position before
reading. The consumer releases its read position only after copying; the producer
acquires it before reusing storage. Neither side changes the other side's cursor.
Ring storage is preallocated at the next power-of-two size for safe cursor wrap,
while admission enforces the smaller logical cap: 12 packets, or 120 ms.

The iOS worker validates and writes PCM. A full ring refuses a complete new packet;
it never overwrites data being rendered. The audio callback copies available frames
into the engine's planar output, zeroes any shortfall and releases capacity directly.
There is no player completion callback in this path. Swift integer atomics require
macOS 15/iOS 18 for the ring; Relay's current app targets are newer.

**PROVISIONAL:** prebuffer at least four packets and at least one observed render
quantum plus two packets, capped at 12 packets. Use actual callback frame requests,
not only AVAudioSession's reported duration. Retain the largest requirement until
stop. An actual starvation inserts silence and re-primes. Quanta larger than the
cap cannot be serviced continuously by this policy and remain a release limitation.
Continuous capture/playback clock-drift compensation remains **OPEN**.

## Metrics and lifecycle

The render thread publishes integer counters only. The worker samples them at most
four times a second and once at stop. New media counters `renderedFrames` count
frames copied from the ring, including any silence already synthesized by the
network deadline layer. `renderSilenceFrames` counts zero fill at the renderer,
including initial priming. Neither counter proves audible hardware output.
Playback underruns now count actual ring starvation after priming. Pending-frame
occupancy excludes samples already handed to the engine. Overflow still counts
rejected chunks and frames. AVAudioPlayerNode scheduled-buffer counters remain
zero for this path; do not mistake that for failed live rendering.

The report context identifies the player implementation, largest actual callback
quantum, logical capacity and final target. Stop first quiesces the media receiver,
then stops the engine and records counters before releasing its ring and audio
session lease. Live stop discards the remaining bounded audio immediately.

## Validation

Tests check exact mono/stereo samples, planar channel mapping, storage wraparound,
varying render quantum sizes, full-buffer rejection, zero-fill and rebuffering,
1,000 render cycles without completion callbacks, and simultaneous producer and
consumer execution. These establish memory/ordering policy, not Wi-Fi or lock-screen
quality. Use Thread Sanitizer on the concurrent test and build the physical-iPhone
app before the next listening run. All five ring tests passed with Thread
Sanitizer, including simultaneous production and rendering; no races were reported.
The physical-iPhone integration build also passed. These results do not establish
screen-off listening quality.

The iPhone integration routes only live DTLS PCM to `RelayIOSLiveAudioPlayer`.
The receiver is stopped before the renderer at stream end, connection failure or
reconnect, preventing writes into a stopped stream. The audio session lease is
released after engine stop. Final metric export samples the renderer first and
retains its configuration in report context. Background audio capability stays
enabled; display wakefulness is not required by the implementation.

Validation for this integration: 99 shared tests passed (88 core XCTest, seven
transport XCTest and four Swift Testing security cases); the device-targeted iOS
build succeeded. The five ring tests also passed with Thread Sanitizer enabled.
The next physical run must compare awake and screen-off listening, local ring
overflow/underruns, network concealment and actual render quantum. Keep the Mac,
router, clip, transport and network deadline settings unchanged for that comparison.

References:
- [Apple: source-node rendering](https://developer.apple.com/documentation/avfaudio/avaudiosourcenode/init(format:renderblock:))
- [Apple: render block parameters and constraints](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock)
