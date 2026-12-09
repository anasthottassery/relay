# Adaptive network playout: regression and device checklist

Build label: `adaptive-media-buffer-20261208`.
Policy: [adaptive network playout](../architecture/adaptive-network-playout.md).
Physical 2.4 GHz listening acceptance is **pending**, not implied by build success.

## Reproduction and automated evidence

The old fixed 80 ms deadline is shorter than delivery variation seen in the
[paired 2.4 GHz capture](media-delivery-scheduling.md). Replay a deterministic
packet stream with deliveries grouped every 200 or 260 ms, using a local simulated
clock. Compare the same schedule under fixed and adaptive policies. The fixture
models measured-scale bursts; it is not the original raw capture.

```sh
swift test --package-path RelayCore --filter RelayAdaptivePlayoutTests
swift test --package-path RelayCore
```

On 2026-12-08 all 13 adaptive regressions passed. For each 20-second burst case,
fixed buffering concealed more than 500 packets after the first second. Adaptive
buffering concealed none after that first second, grew once, and had less than
one tenth of the fixed policy's total concealment. Stable 20 ms deliveries kept
the 80 ms target without concealment or late packets. Independent-clock,
wraparound, loss/outage boundaries, duplicate, starvation, fragment
expiry and coupled-render cases passed. Genuine packet loss remains visible.

The complete shared package passed 136 Core XCTest, 12 Security XCTest and nine
Swift Testing tests. iOS integration: 27 simulator tests passed with zero failures
and zero skips. Mac integration: 22 tests passed (23 parameterized executions),
zero failures and zero skips. The signed physical-iPhone build passed; signing profiles were
refreshed through Xcode without changing project signing settings. The updated
iPhone app was installed successfully on December 8; physical listening is not
yet verified.

Five-minute burst simulations produced no post-warmup concealment but reached
395–417 ms of synthetic source-to-deadline age. The 300 ms target cap is **not**
a total-latency guarantee. Do not claim acceptable movie lip-sync from these tests.

## Instrumentation contract

Production receiver construction and pause/resume both use
`RelayLiveMediaBuffering`. Wire protocol, sender PCM and discovery are unchanged.
The implementation label and transport description identify the new policy.

| JSON field | Definition |
| --- | --- |
| `context.deadlineInitialTargetMilliseconds` | 80 ms for a fresh sharing/resume timeline |
| `context.deadlineTargetMilliseconds` | Last sampled adaptive target for the current timeline |
| `context.deadlineMaximumTargetMilliseconds` | 300 ms configured adaptive target ceiling |
| `context.deadlineCapacityPackets` | 64 complete packets maximum; capacity is not the target |
| `context.reassemblyLifetimeMilliseconds` | 340 ms from first fragment; incomplete packets remain bounded |
| `snapshot.counters.mediaEvents.playoutTargetAdjustments` | Number of actual target increases during this metrics run |
| `snapshot.counters.mediaEvents.playoutAddedDelayPackets` | Sum of inserted deadline shifts, in 10 ms packet intervals, over this metrics run |

Counters accumulate across sharing attempts in the same run; the target context
is a last snapshot and resets to 80 ms on a new timeline. An absent event counter
means no event was recorded, not unknown target configuration. Added delay is not
one-way latency or output audio duration. It is deliberately separate from
`concealedPackets`, `latePackets`, `expiredReassemblies`, renderer underruns and
render silence. A target increase can briefly empty the renderer; its normal
underrun/re-prime counters still expose that cost. Do not sum related counters
into a fabricated packet-loss percentage.

## Physical device acceptance

Use the same clip, router, positions and volume. Confirm the implementation label
on the phone; collect reports on Stop Sharing. Do not compare runs on unidentified
builds, or assume a strong signal implies stable packet timing.

1. Put both devices on 2.4 GHz. Share continuously for two minutes: one minute
   with the phone awake, one with its display off. Distinguish the initial
   adjustment from repeated breaks after the first few seconds.
2. Stop sharing, verify Mac sound returns and the paired session remains usable.
   Start again. Pause/resume from the phone; verify no stale audio is replayed.
3. Repeat the same two-minute scenario on 5 GHz. Check that quality remains good
   and the target stays near its initial value on a stable run.
4. Run 2.4 GHz for at least 15 minutes, including a movie scene with visible speech.
   Record breakup frequency and lip-sync tolerance as separate observations.
5. Compare target adjustments, late/concealed packets, partial expiry, arrival
   intervals, renderer underruns/overflows and elapsed active sharing time. Exclude
   intentionally paused intervals when interpreting audible defects.

If the target stays capped while late/concealed audio persists, do not repeatedly
increase the cap without a latency decision. Inspect loss, arrival timing, sender
and renderer reports first. This bounded change cannot repair permanent packet
loss or arbitrary half-second/multi-second delivery outages. Codec/FEC or further
network work requires separate evidence and review.
