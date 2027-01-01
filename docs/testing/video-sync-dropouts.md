# Reducing audible gaps at fixed playback deadlines

The [priority trial](low-latency-delivery.md#6-mac-voice-scheduling-trial-28-december-2026)
left 1,045 wholly empty slots and 81 runs of at least six missing slots
before repair. The listener still heard breaks. Keep the Video sync
deadline, primer, filter, grant lifetime and remote source unchanged.

## 1. Recover the unused end of a late packet

The [original repair queue](late-pcm-repair.md) replaced a hole only
when the entire packet was still editable. A late arrival can miss this
cutoff by a single frame while hundreds of frames remain unused.

For example, suppose a 480-frame stereo packet has reached the first
240-frame callback. With 240 frames consumed and a protected 32-frame
filter window, 208 frames remain. Keep frames 0–271 untouched. Blend the
first 48 writable frames into original audio, then copy the other 160 at
their original offsets. A 5 ms callback does not always consume exactly
240 source frames. The consumer computes the offset from its actual cursor.

- The producer checks eligibility before publishing a repair. The render
  consumer checks again in case it progressed or discarded the old stream.
- The absolute frame position distinguishes a slot from later storage reuse.
  Only a wholly missing slot with at least 1 ms left qualifies for a tail.
  Never splice a partial slot after playback starts. It may have valid samples.
- The original queue held four offers. The [reserve update](delivery-batching.md#4-keep-the-copy-budget-fixed)
  still caps copies at four. The renderer never allocates or waits. No
  repair advances the read or write cursor.
- Count tails and their restored frame spans separately. A tail includes
  its blend and cannot also count as a complete repair. These counters
  describe an edit before render, not a guarantee that the listener heard it.

The new option defaults off in this step. The app will select it explicitly.
Run `swift test --package-path RelayCore --filter 'RelayLatePCMTests|RelayPCMRenderRingTests|RelaySpeakerOnsetTests'`.
All 16 passed, including the 44.1 and 48 kHz stereo cases, wraparound,
the filter boundary, stale destination rejection and playback onset.

## 2. Conceal short losses without holding back the next packet

**EXPERIMENTAL.** Recovery can restore real samples that arrive late.
Concealment is a short estimate for a still-empty deadline. It cannot
restore dialogue lost during a long outage. Neither operation changes the
number of frames, clock feedback or the sequence of any future packet.

[RelayPCMConcealment](../../RelayCore/Sources/RelayCore/RelayPCMConcealment.swift)
retains two consecutive real 10 ms packets. At a whole miss it compares
the last 5 ms to offsets of 2.5–15 ms. A coarse search and a full-rate
local refinement use summed squared differences divided by the energy
of both windows. A common lag keeps the stereo channels aligned.

- At a normalized error of at most 0.15, continue the matched cycle,
  blending from the previous boundary, sustaining up to 10 ms and fading
  to zero by 30 ms. These are tuning choices, not listening guarantees.
- With no match, taper the last usable frame to zero over 1 ms. Empty
  history, silence or an invalid boundary leaves the slot silent.
- Never train on predictions. Pass original and partial packets unchanged.
  A sequence jump, partial, discard, or new stream breaks the history.
  Replacement slots keep their original sequence and hole status so real
  PCM can supersede them. No lookahead, extra timer or render-thread search.

Run `swift test --package-path RelayCore --filter RelayPCMConcealmentTests`.
Four tests passed. In the four-second, 48 kHz stereo replay, eight synthetic
delivery holds from 110 to 230 ms caused 37 whole misses. The new path
prepared 20 continuation slots and restored 2,832 tail frames. Against a
sample-aligned, independent ideal ring, summed left-channel absolute error
fell from 3,559.78 to 1,698.89. Every 5 ms callback matched the old path
in frames rendered, consumed, queued and clock correction. All previously
exact callbacks stayed exact. The input is a deliberately periodic test
signal. This cannot establish a percentage improvement for speech or Wi-Fi.

## 3. Enable the two paths on iPhone Video sync

`video-gap-repair-v1` uses the bounded estimator on the existing serial
playback writer. It runs before ring publication, outside the real-time
callback. Full handoff time includes that work. The PCM write timer still
covers ring publication only. The renderer checks any replacement against
its latest read cursor. The Continuity preset keeps its old behavior.

A paused or detached writer, hard recovery, invalid buffer or rejected
write must drop its history. Starting a new stream constructs a new
estimator. Check `context.gapTreatment` for `tail-repair+causal-30ms-v1`.
All four events below accumulate per connection. Use a fresh connection
per test. Keep the old missed-deadline and recovery counters.

| Event | Meaning |
| --- | --- |
| `continuationSlotsQueued` | Predicted 10 ms slots submitted successfully, including the taper |
| `fadeSlotsQueued` | Slots with just the short fade to silence |
| `repairedTailPackets` | Whole misses with an original suffix restored by the consumer |
| `repairedTailFrames` | Source frames used in those suffixes, including the blend |

An estimate can later be repaired. Do not sum queued estimates and repairs
as a measure of audible output. The simulator ran all three
`RelayIOSTests/RelayPlaybackWriterTests`, including full repair after a
prediction and a discard followed by silence. Both apps built and passed
signature checks. Listening on an actual device remains a separate test.

## 4. Compare source coverage honestly

Use the [receiver comparison workflow](controlled-video-comparison.md)
for repeated same-format trials. In a report from this build, let `C` be
all concealed slots at handoff, `P` slots with partial data at handoff,
`W` subsequent full repairs of whole misses, `R` full repairs of partial
slots, and `T` suffix-only repairs. A tail can come only from a whole miss.

- Slots with no original samples after repair = `C − P − W − T`.
- Slots with some original samples remaining incomplete = `P − R + T`.
- Together those add to `C − W − R`. A suffix cannot make a packet whole.

Predictions move neither total. The six-slot burst rate still describes
handoff before repairs. Older reports have zero suffix repairs. The scorer
rejects impossible counts before subtraction. The complete package suite
passed 232 tests, including the coverage calculation and invalid counts.

## 5. Device result and writer cost, 29 December 2026

**Listening failed.** Frequent breaks remained with good sync. The iPhone
13 reported one compact stereo interval on headphones with 5 ms I/O, a
1,440-frame first prime and Video sync at 30–100 ms. Mac Wi-Fi sampled
channel 1 at −75 dBm. All 15 sender chunks and the control session
matched. The two exports had matching media events.

Of 7,727 slots, 757 were concealed, including 57 partials. Full repairs
covered 115 empty and four partial slots. Another 53 tails restored
18,365 frame positions. That leaves 532 slots without original audio
(6.88%) and 106 incomplete. The writer queued 73 continuation slots and
68 fades. The renderer reported 18 underruns. Forty post-warmup runs of at
least six empty slots remained before repair. There were 144 active
fragment gaps over 100 ms and six such sender submission gaps. The network
conditions differed from yesterday. Do not credit all rate changes to code.

### Regression and correction

The first phone implementation spent more than 10 ms in 96 handoffs.
The maximum was 16.54 ms, while queue wait peaked at 0.097 ms and PCM
write at 0.316 ms. These separate maxima cannot be subtracted. The
calculation between those stages needed its own measurement.

`video-gap-repair-v2` keeps packet ownership, clocks and the serial
writer in Swift. [RelayDSP](../../RelayCore/Sources/RelayDSP/RelayDSP.c)
performs the fixed-size search and blend with one synchronous call.
No allocation, retained pointers or callbacks in C. The inputs are
validated against the two supported frame counts, channel count, history
length, replacement size and allowed period. The render callback never
calls the estimator.

Run `swift test --package-path RelayCore --filter RelayPCMConcealmentTests`.
For 100 first losses after two matching stereo packets in local Mac Debug
builds, median / p95 fell from 1.894 / 1.970 ms to 0.054 / 0.059 ms.
The replay still produced the same 20 continuations and 2,832 tail frames
with the same timing and aggregate waveform error to five decimal places.
This measures computation only. Verify actual handoff intervals on iPhone.

## 6. Shorten the wait for fresh capture after a hard reset

During the first device run seven hard recoveries took 5.884 s from
trigger to the next fresh handoff. Probing alone consumed 4.589 s. Three
probe intervals exceeded a second and accounted for 3.959 s of that wait.
Of 467 Mac packets rejected by the grant check, 420 were waiting for a
new grant after a probe. These intervals can overlap with radio stalls.

**EXPERIMENTAL** in `video-recovery-pair-v1`. Previously a path returning
echoes in 150 ms could be quiet for one second before those responses
qualified. For Video sync, after 250 ms of probing, two matching replies
with increasing IDs, each over 100 ms and at most 200 ms old, received
25–200 ms apart, can end probing. A reply over 200 ms clears the evidence.
An isolated response or two replies delivered in a single burst cannot do
this. Count successes under `earlyVideoProbeReplies` within total replies.

An echo contains no playable PCM. Invalidate every old ID, grant again,
and accept only a new capture. Preserve the 100 ms fast path, original
one-second fallback, 200 ms absolute echo ceiling and 400 ms media bound.
There is a tradeoff. Starting too early on a still congested path could
cause another reset. Compare resets and time to fresh audio together.
Continuity retains its previous rule.

Run `swift test --package-path RelayCore --filter 'RelayPlayoutAgeTests|RelayMediaFreshnessTests|RelayDatagramMediaTests|RelayGrantInterruptionTests'`.
All 32 passed. The FIFO test now constructs the actual selected freshness
policy and feeds it measured grant ages. With a steady path the Video sync
fixture retained 30 ms at first and last handoff. After the slowdown the
last observed age was 40 ms. Neither number includes hardware latency.

## 7. Verify the writer fix on the phone, 29 December 2026

The same Mac process used normal scheduling on channel 1. We requested
the same awake headphone test. Both receivers confirmed compact PCM, one
active interval, 5 ms I/O, a 1,440-frame prime, 30–100 ms playout and
the 400 ms grant ceiling. Each control session and all 15 Mac chunks
matched. Duplicate Stop and Disconnect exports agreed on media counters.

| Measurement | First phone build | Faster writer and paired replies |
| --- | ---: | ---: |
| Mac signal sample | −75 dBm | −74 dBm |
| Longest playback handoff | 16.54 ms | 2.84 ms |
| Handoffs over 5 ms | 117 / 7,727 | 0 / 7,316 |
| Slots with no original audio | 532 / 7,727 (6.88%) | 615 / 7,316 (8.41%) |
| Incomplete slots after repair | 106 | 182 |
| Runs of ≥6 whole misses per 10,000 steady slots before repair | 52.42 | 59.27 |
| Tail repairs / restored frame spans | 53 / 18,365 | 67 / 18,020 |
| Underruns | 18 | 7 |
| Full resets / total seconds to fresh PCM | 7 / 5.884 | 3 / 1.096 |
| Active receiver fragment gaps over 100 ms | 144 | 100 |
| Mac submission gaps over 100 ms | 6 | 2 |

**The writer regression was absent in this run. Listening still failed.**
The listener heard frequent breaks and retained sync both times. All three
accepted echoes in the second run were within 92.04 ms. None needed paired
replies. The shorter recovery total cannot be attributed to that change.

The second run had a 271.35 ms callback gap returning at sequence 3. The
longest receiver tick interval inside it was 5.66 ms. The first Mac stamp
rejection was at sequence 54. A late packet can repair an unread suffix
but cannot change audio the speaker already consumed. An endpoint callback
gap is not proof of radio loss. Isolate the route before further tuning.

All 235 package tests and three iOS simulator writer tests passed on the
updated implementation. Signed Debug builds succeeded for iOS and macOS.

## 8. A lossless transport experiment for duplicated channels

**EXPERIMENTAL.** Keep the selected sample representation. For the
existing compact stream, compare the already quantized S16LE left and right
words. If all 480 pairs are identical, transmit one copy. The receiver
reconstructs the exact same two Float32 channels as ordinary compact
delivery. There is no mixing, resampling, additional quantization, buffering
or dependence on any other packet. Full-precision streams are untouched.

The optional RLYD version 4 uses the existing 40-byte grant header, flags
and reserved bytes zero, fragment index 0, count 1. Total payload is either
960 bytes (480 little-endian words) or two zero bytes for 480 silent stereo
frames. Reject all other sizes, nonzero silence markers, missing grants,
mixed fragments or unnegotiated V4. Restore 3,840 logical bytes and the same
sequence and grant before playout. If a single pair differs, the V3 bytes,
fragment boundaries and partial-repair behavior stay unchanged.

Each qualifying packet uses 1,000 or 42 bytes including Relay headers,
down from 2,000. This trades the chance of receiving half a packet for
one smaller transmission. Independent stereo may offer almost no savings.
The shorter silence marker exposes silent intervals via datagram length.
Keep this behind a mutually agreed debug trial pending evidence.

Run `swift test --package-path RelayCore --filter 'RelayCompactPCMTests|RelayMediaGrantTests|RelayPartialPCMTests'`.
All 16 passed. Tests include exact stereo restoration, a one-bit difference
in the final pair, bad markers, unnegotiated versions and header validation.

## 9. Restrict the trial to matching Debug peers

The iPhone advertises `supportsChannelCopy` only in Debug with compact
audio enabled. The Mac must also be in Debug, launched once with
`--relay-test-channel-copy`, and negotiating granted 48 kHz compact stereo.
Only then may its offer include `usesChannelCopy`. The phone rejects
unadvertised support and offers without compact grants. A normal launch
and older peers retain the existing protocol. Confirm
`context.channelCopy` on the phone. The comparison tool rejects mixed
settings. There is no change to the stored audio preference.

Use sender media events at disconnect to measure eligibility without
retaining audio. `copiedChannelPackets` counts identical non-silent pairs,
`copiedSilentPackets` counts exact zero packets and
`distinctStereoPackets` counts V3 fallback. Compare non-silent eligibility
separately. Each copy saved one datagram, with 1,000 bytes saved for a
non-silent packet or 1,958 for silence. These are submitted application
bytes before network overhead. They reveal neither delivery nor airtime.

Run `swift test --package-path RelayCore --filter 'RelayCompactPCMTests|RelayDatagramMediaTests|VideoComparisonTests'`.
All 23 passed. Encrypted loopback delivered the same input in one or two
datagrams according to negotiation. Both signed Debug apps built.

## 10. Test lossless channel copying on 2.4 GHz, 30 December 2026

**Keep channel copying experimental.** The listener heard fewer breaks
than on earlier attempts, unchanged quality and good lip sync with copying.
The normal run sounded about the same and stayed in sync. This pair
demonstrates a byte saving. It gives no evidence of an audible advantage.

### Method

Use the same Debug build (`b6e9ca7`, `video-channel-copy-v1`). Run the
Mac once with the flag in section 9, then relaunch normally. Request the
same minute of dialogue, fixed positions, headphones, awake display and
a fresh connection per run. Stop Sharing in the Mac window and disconnect.

Both iPhone exports per run agreed on media events and stream diagnostics.
Count each stream once. Match the control session and all 15 Mac chunks
per stream. Verify each pair with `relay-metrics-compare --media-timing`.
Compare the aggregate counters via section 4. The four-run receiver
comparison requires a fixed wire mode and does not apply to this pair.

Both runs used one active interval, compact 48 kHz S16LE stereo, Video
sync, interactive video scheduling, headphones, 5 ms I/O, a 1,440-frame
prime, 30–100 ms playout targets and a 400 ms grant limit. The Mac reported
2.4 GHz channel 1 at 20 MHz in each run. We asked for 2.4 GHz on the
iPhone but did not independently verify its band.

| Measurement | Copy enabled first | Normal second |
| --- | ---: | ---: |
| Mac signal sample | −69 dBm | −67 dBm |
| First to last Mac submission | 72.56 s | 59.92 s |
| Audio packets submitted / rejected by grant check | 7,202 / 54 | 5,973 / 20 |
| Mac submission gaps over 100 ms | 2 | 1 |
| iPhone fragment callback gaps over 100 ms | 161 | 90 |
| Same callback gaps per minute of Mac submission span | 133.1 | 90.1 |
| Longest receiver tick gap inside those gaps | 7.04 ms | 9.62 ms |
| Longest playback handoff | 1.86 ms | 1.75 ms |
| Concealed / initially partial / whole repairs / partial repairs / tail repairs | 970 / 27 / 206 / 6 / 115 | 428 / 45 / 93 / 4 / 46 |
| 10 ms slots with no original audio after repair | 622 / 7,240 (8.59%) | 244 / 5,966 (4.09%) |
| Slots still incomplete after repair | 136 (1.88%) | 87 (1.46%) |
| Runs of ≥6 whole misses before repair / post-warmup slots | 58 / 7,150 | 25 / 5,876 |
| Same runs per 10,000 post-warmup slots | 81.12 | 42.55 |
| Render underruns | 2 | 3 |
| Hard recoveries / time to fresh output | 1 / 205 ms | 1 / 134 ms |

### What the optimization saved

Calculate the size of the **same 7,202 submissions** in both modes.
Ordinary compact stereo would use 14,404 datagrams and 14,404,000 bytes.
The trial sent 924 exact zero packets, 188 identical non-silent pairs
and 6,090 distinct pairs.
That gives 13,292 datagrams (7.72% fewer) and
`924 × 42 + 188 × 1,000 + 6,090 × 2,000 = 12,406,808` bytes (13.87% less).

Silence accounted for 90.6% of saved bytes. Only 188 of 6,278 non-silent
packets qualified, saving 1.50% of non-silent bytes. These are Relay bytes
before DTLS and lower layers. The reports cannot measure radio airtime.

### Limits and decision

The first run had 4.50 percentage points more wholly missing slots after
repair. A missing slot can cover silence or contain an estimate. The
renderer also counts silence while waiting to prime. Neither counter
identifies audible breaks. Use aggregate gap counts because the bounded
incident list retained only 96 of the first run's 161 fragment gaps.

One ordered pair with unequal lengths and changing radio conditions
cannot establish that copying caused the difference. Lip sync was judged
by ear and eye. Leave normal stereo and playback timing unchanged. Before
reconsidering the default, repeat in both orders with a fixed playback
window and score non-silent intervals separately. Investigate why the
iPhone sees long gaps despite regular Mac submissions and receiver ticks.

Reran the focused command in section 9. All 23 tests passed.
