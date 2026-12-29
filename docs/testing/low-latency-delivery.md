# Reducing delivery gaps without extending the playout deadline

## 1. Reduce work per stereo packet

The [paired trace](transport-timing-20261228.md) showed gaps in both
directions with the receive timer still running. The first experiment
reduces traffic without changing network targets, capture cadence or the
number of samples played. It does not assume Wi-Fi speed or band.

| 48 kHz stereo, 10 ms | V2 | Optional V3 |
| --- | ---: | ---: |
| Frames and channels | 480 × 2 | 480 × 2 |
| Payload bytes per packet | 3,840 | 1,920 |
| Datagram count per second | 400 | 200 |
| Bytes per second including Relay headers | 400,000 | 200,000 |

These are application bytes before DTLS, IP, Wi-Fi and control traffic.
Fewer datagrams should reduce work on a busy path. A single missing V3
fragment costs 5 ms of audio instead of 2.5 ms. Actual airtime and break
rates require physical measurement.

**EXPERIMENTAL.** V3 is an optional DTLS extension to the
[Float32 contract](../architecture/p5-audio-format.md). The V1 audio format,
V1/V2 datagrams and fixture protocol remain unchanged. Use V3 only with
negotiation, a nonzero grant and 48 kHz stereo. The RLYD version is 3.
The V2 grant header stays 40 bytes. Total wire payload is 1,920 bytes,
indices 0 and 1 each carrying 960 bytes. Reject mixed versions or grant IDs.

[Conversion](../../RelayCore/Sources/RelayCore/RelayCompactPCM.swift)
rounds interleaved samples to little-endian signed 16-bit integers. It clamps
out-of-range peaks and maps nonfinite inputs to zero. Quantization sacrifices
precision. It introduces no codec lookahead, frame aggregation or resampling.
Each decoded half restores 240 Float32 stereo frames before partial playout.
The other half can still repair the same slot before render.

Run `swift test --package-path RelayCore --filter 'RelayCompactPCMTests|RelayMediaGrantTests|RelayMediaTests|RelayPartialPCMTests|RelayLatePCMTests'`.
All 29 passed, including reversed halves, malformed headers, exact stereo
order, both half-loss cases and late completion at the original sequence.

## 2. Negotiate compact delivery independently of playback

`compact-transport-v1` adds two optional fields on the existing paired
control channel. The iPhone advertises `supportsCompactPCM` in hello when
**Compact Wi-Fi audio** is enabled. The Mac selects `usesCompactPCM` on
the stream offer only when both grant support and 48 kHz stereo are present.
An absent flag preserves the legacy path. Reject an unadvertised upgrade.
The setting applies on reconnect. Debug builds start enabled for this
experiment. Release builds start at the original precision unless opted in.

Use one stream per connection. Check `context.mediaWirePCM` for `s16le`
or `f32le`. Payload bytes at capture and after decoding remain Float32.
The transport byte counts and datagram counts show the difference.
Compare absolute gap durations and rates per scheduled slot. A different
fragment count changes the denominator of per-datagram rates.

The encrypted loopback test transfers one full 480-frame stereo packet
in two datagrams, with the same 30 ms initial target. Six malformed
submissions first exercise release of every reserved send slot.
Run `swift test --package-path RelayCore --filter 'RelayCompactPCMTests|RelayDatagramMediaTests|RelayMediaGrantTests'`.
Both apps built and passed code-signature verification. The 18 checks
passed, and the legacy Float32 replay matched the pre-change digests.

## 3. Renew grants when little headroom remains

On 2.4 GHz the listener still heard frequent breaks with good sync on
`compact-transport-v1`. The single listening interval used headphones,
Video sync and signed 16-bit stereo on the wire. The Mac sampled channel 1
at −74 dBm. Count Stop Sharing and Disconnect exports of the same stream once.

| Result | Previous Float32 trace | Compact transport only |
| --- | ---: | ---: |
| Whole slots missing after repair | 1,695 / 5,528 (30.66%) | 1,550 / 5,538 (27.99%) |
| Render underruns | 29 | 37 |
| Active fragment callback gaps over 100 ms | 158 | 146 |
| Ordinary grant arrivals over 100 ms apart on Mac | 163 | 217 |
| Packets withheld for expired grant / awaiting grant after probe | 225 / 453 | 239 / 546 |
| Recoveries / time from trigger to fresh handoff | 12 / 8.50 s | 17 / 10.32 s |

These two sessions do not establish a win. The iPhone issued ordinary
grants at most 57.62 ms apart within intervals. The Mac observed gaps up
to 990 ms. An additional grant can help if it gets through before a stall.
It cannot cross a path that is blocked in both directions.

**EXPERIMENTAL** in `adaptive-grants-v1`. For Video sync, a grant age of
250 ms at assembly leaves 150 ms of the 400 ms budget. That is one normal
renewal plus the 100 ms maximum target. At or beyond this point, or after
an expired fragment or output, request a new ID every 25 ms for one second
after the last pressure signal. Ordinary cadence is 50 ms otherwise.
The timer still ticks every 5 ms. Never queue a second outstanding send,
send catch-up bursts or accelerate probes. The upper bound on extra grant
payload is 20 × 32 bytes per second before network overhead.

Keep 17 IDs to cover both ends of the inclusive 400 ms validity window
at 25 ms spacing. Invalidation clears the window and boost, never the ID
counter. The Mac still requires a grant received by capture, local grant
age under 300 ms and capture age under 80 ms. No sender update is needed.
`mediaGrantCadence` describes the policy. `acceleratedMediaGrants` counts
sends attempted in fast mode, not successful arrivals.

Run `swift test --package-path RelayCore --filter 'RelayMediaFreshnessTests|RelayDatagramMediaTests|RelayMediaMonitorTests|RelayMediaGrantTests'`.
All 27 passed, including the expiry boundary and a delayed return path.
The synthetic example demonstrates an opportunity, not its frequency.

## 4. Preserve a fresh tail behind an expired burst

In the compact run, 13 of 17 resets began after three consecutive expired
nonempty outputs. Each full recovery invalidates the Mac's grants, stops
PCM, waits for an echo, then waits for newly authorized capture. The phone
spent 6.38 s probing. If fresh data is already queued behind old data,
clearing the queue also throws away audio that could meet its deadline.

**EXPERIMENTAL** in `video-expiry-recovery-v1`. For Video sync only, keep
the existing deadline timeline running during a short recovery attempt.

1. Replace each expired real or partial output with an empty slot of the
   same sequence. Clear the previous sample used for edge fades. Never
   hand expired PCM to the ring or grant it a new timestamp.
2. On the third consecutive expiry, if a complete assembly arrived within
   100 ms, keep issuing ordinary grants. Leave the ring, sequence clock
   and queued audio in place. Continue popping at the normal deadlines.
3. The next valid nonempty output ends the attempt. More expiries, silence
   and assemblies cannot extend its fixed 100 ms window. At expiry, or if
   the independent 120 ms stale-fragment or 450 ms assembly-stall condition
   trips, take the existing probe path. No recent assembly means immediate
   probing. Pause clears the attempt and all grants.

The 100 ms is a bound on deferring a reset, never a playout hold. It can
delay hard recovery on a truly blocked path. The 30–100 ms target range,
400 ms grant limit, probe acceptance and render priming stay unchanged.
Continuity keeps its original policy.

Compare `expiryRescueAttempts`, `expiryRescueFreshOutputs` and
`expiryRescueEscalations`. A pause or stop may truncate a window. Probe
timings start at escalation. Expired Video sync slots now count as whole
misses, whereas previous builds omitted them from the slot denominator.
Compare renderer silence and the listener's experience alongside the rates.

The deterministic test feeds three packets that are valid at 380 ms and
expired at 410, 420 and 430 ms. The fourth packet has a fresh ID and plays
at its original 440 ms deadline. Separate tests force escalation and pause.
42 focused checks passed across freshness, DTLS, metrics and PCM playout.

## 5. Paired endpoint reports and one sender experiment

The second run used the same Mac process and the new receiver. We requested
the same dialogue, positions, headphones and awake display on 2.4 GHz.
Each report confirmed one interval, compact stereo, headphones, 5 ms I/O,
1,440-frame first prime, Video sync, a 30–100 ms target and the 400 ms age
bound. Both sessions matched their Mac control IDs and all 15 media log
chunks. The two saves per session contained identical stream reports and
media events. No independent measurement of screen state or iPhone band.

| Measurement | Compact transport only | With grant and recovery changes |
| --- | ---: | ---: |
| Mac channel 1 signal sample | −74 dBm | −72 dBm |
| Mac capture candidates | 6,715 | 6,696 |
| Whole slots missing after repair | 1,550 / 5,538 (27.99%) | 869 / 5,964 (14.57%) |
| Incomplete partial slots after repair | 44 | 43 |
| Post-warmup runs of ≥6 empty slots before repair | 102 | 67 |
| Underruns | 37 | 8 |
| Mac rejected grants at capture (expired / waiting after probe / too new) | 239 / 546 / 25 | 29 / 374 / 30 |
| Full resets / completed with fresh output | 17 / 17 | 9 / 8 |
| Time probing | 6.38 s | 4.00 s |
| Mac gaps between submissions over 100 ms | 17 | 7 |
| iPhone active fragment gaps over 100 ms | 146 | 120 |

The receiver attempted 1,574 fast grants. Eight of 14 rescue windows
reached a fresh handoff and six escalated. Eight completed hard recoveries
took 5.16 s combined. One ended 1.38 s after its trigger without a fresh
handoff. Avoid comparing only the completed subset. Grant arrivals on the
Mac still had 194 intervals over 100 ms. The iPhone's longest tick gap
within the 120 fragment gaps was 11.3 ms. No IP timestamps were available.

**Listening acceptance failed twice.** The listener reported frequent
breaks and retained lip sync. One run per setting cannot isolate the impact
of either receiver change. Even the improved numbers are within the
[previous range of variation](video-sync-24ghz-20261227.md). Mac submission
and iPhone callback intervals have different boundaries. Do not subtract
their counts to estimate packet loss.

### Isolate outgoing scheduling

Use the same receiver and launch the Debug Mac app with
`--relay-test-compact-voice`. Only compact DTLS on the sender requests
`interactiveVoice` instead of `interactiveVideo`. [Apple's service class
documentation](https://developer.apple.com/documentation/network/nwparameters/serviceclass-swift.enum)
describes an outgoing scheduling preference. A log confirms the request
only. It cannot establish what the access point actually did. Check the
Mac's `Media scheduling` log by stream ID. The receiver reports its own
class. Relaunch normally to clear the experiment. Release ignores the flag.

Run `swift test --package-path RelayCore --filter RelayDatagramMediaTests`
and `swift test --package-path RelayCore -c release --filter testSchedulingTrialRequiresAnExplicitCompactMacDebugLaunch`.
All ten Debug cases and the Release guard passed. Compare arrival gaps,
missed slots, recovery and listening quality under the same sync limits.

## 6. Mac voice scheduling trial, 28 December 2026

**Decision — keep the default.** The listener heard frequent breaks with
correct lip sync in both runs. The Mac log confirmed the voice request
for the second stream. The app was relaunched without the flag afterward.

We matched all 15 Mac log chunks and the control session for each trial.
Stop and Disconnect had the same media event totals. Count each pair once.
Both receivers ran `video-expiry-recovery-v1` with compact stereo, Video sync,
headphones, 5 ms I/O, a 1,440-frame first prime and a 400 ms grant limit.

| Measurement | Ordinary scheduling | Voice scheduling |
| --- | ---: | ---: |
| Mac signal on 2.4 GHz, channel 1 | −72 dBm | −73 dBm |
| Empty 10 ms slots after repairs | 869 / 5,964 (14.57%) | 1,045 / 6,516 (16.04%) |
| Post-warmup runs of six or more empty slots before repair | 67 | 81 |
| Render underruns | 8 | 4 |
| Full recoveries | 9 | 3 |
| Seconds probing | 4.00 | 1.39 |
| Mac submission gaps over 100 ms | 7 | 3 |
| iPhone fragment callback gaps over 100 ms | 120 | 143 |

Fewer underruns can coexist with more missing sound. A renderer consuming
a scheduled block of silence still has data to read. The rate above counts
whole slots after repair and excludes time with the timeline stopped.
The different run lengths and one observation per condition preclude a
causal comparison.

The first long gap on the phone ended at sequence 30 after 128.89 ms.
Its longest receiver tick interval was 5.67 ms. The first Mac grant
rejection came at sequence 83. Grant rejection cannot explain every gap.
There were no IP receive timestamps. These reports cannot distinguish
radio contention, access point queues and operating system delivery.

Keep the 30–100 ms Video sync target, renderer priming and freshness checks
fixed. Evaluate changes against the sound that reaches the listener and
track any synthesized samples separately from recovered source audio.
