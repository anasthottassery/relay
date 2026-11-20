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

`RelayPCMRenderRing` in RelayCore owns interleaved Float32 storage, copy/zero-fill
rules and optional fractional resampling. The live path now enables
[continuous clock discipline](clock-discipline.md); direct-copy mode remains
available for existing callers. It has one producer and one consumer. The producer publishes
written frames with release semantics; the consumer acquires that position before
reading. The consumer releases its read position only after copying/resampling; the producer
acquires it before reusing storage. Neither side changes the other side's cursor.
Ring storage is preallocated to a power-of-two size including interpolation
lookahead, while admission enforces the smaller logical cap. The live path uses
24 packets (240 ms of PCM capacity); standalone callers still default to 12.

The iOS worker validates and writes PCM. A full ring refuses a complete new packet;
it never overwrites data being rendered. The audio callback resamples available
source frames into the engine's planar output, zeroes any shortfall and releases
consumed source capacity directly. Its coefficient table is built before rendering.
There is no player completion callback in this path. Swift integer atomics require
macOS 15/iOS 18 for the ring; Relay's current app targets are newer.

**EXPERIMENTAL:** the live target is at least four packets plus 32 lookahead frames,
and at least the observed render quantum rounded up to whole packets plus three
packets and lookahead, bounded by the 24-packet cap. Use actual callback frame requests,
not only AVAudioSession's reported duration. Retain the largest requirement until
stop. An actual starvation inserts silence and re-primes. Quanta larger than the
cap cannot be serviced continuously by this policy and remain a release limitation.
Continuous clock correction is implemented but physical listening, latency,
power/CPU and quality acceptance remain open. Capacity accommodates startup bursts;
it is not the target delay. The clock-discipline document gives the current policy
and simulated-clock evidence, superseding the original fixed-rate ring settings.

## Metrics and lifecycle

The render thread publishes integer counters only. The worker samples them at most
four times a second and once at stop. New media counters `renderedFrames` count
output frames produced from the ring, including any silence already synthesized by the
network deadline layer. `renderSilenceFrames` counts zero fill at the renderer,
including initial priming. Neither counter proves audible hardware output.
Playback underruns now count actual ring starvation after priming. Pending-frame
occupancy excludes samples already handed to the engine. Overflow still counts
rejected chunks and frames. AVAudioPlayerNode scheduled-buffer counters remain
zero for this path; do not mistake that for failed live rendering.

The report context identifies the player implementation, largest actual callback
quantum, logical capacity, final target, correction rate and consumed source frames.
Source frames consumed can differ from output frames rendered. Stop first quiesces the media receiver,
then stops the engine and records counters before releasing its ring and audio
session lease. Live stop discards the remaining bounded audio immediately.

## Original direct-copy validation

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
For the current resampling path, see the newer tests and results in
[clock discipline](clock-discipline.md). The original sanitizer result above does
not independently validate the new interpolation path. The next physical run must
compare awake and screen-off listening, local ring
overflow/underruns, network concealment and actual render quantum. Keep the Mac,
router, clip, transport and network deadline settings unchanged for that comparison.

References:
- [Apple: source-node rendering](https://developer.apple.com/documentation/avfaudio/avaudiosourcenode/init(format:renderblock:))
- [Apple: render block parameters and constraints](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock)
