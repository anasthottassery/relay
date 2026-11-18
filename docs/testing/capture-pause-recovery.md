# Recovering the media timeline after capture pauses

## Defect and reproduction

The deadline clock advances every 10 ms, including when it substitutes silence.
Capture sequence numbers advance only when the producer emits an audio packet.
If capture pauses, these timelines can diverge. Previously, resumed packets behind
the expected sequence were rejected forever, even while their sequences advanced
normally. Only a large forward jump could reset the clock.

The deterministic regression plays sequence 0, advances the receiver through a
480 ms source pause, then resumes sequences 1, 2 and 3. The original code fails
the test: it rejects sequence 3 as late and emits silence at sequence 50 instead.
This is a demonstrated policy defect. It is **not proof** that capture pauses
explain all audible breaks reported on the physical devices.

## Bounded recovery policy

Status: **PROVISIONAL**, pending device and long-run validation.

Keep the ordinary late-packet rule, initial prebuffer and storage cap unchanged.
Permit a backward timeline reanchor only when all these conditions hold:

1. At least `capacity` consecutive emitted outputs were concealed (320 ms with
   the current 32-packet policy), and no future packets are queued.
2. The candidate is newer than the last packet actually played, using modular
   UInt32 sequence comparison. Previously played audio must never be replayed.
3. At least three strictly advancing candidate sequences have arrived across
   at least two packet intervals (20 ms). Duplicates, reordering and a single
   instantaneous burst cannot establish this progress by themselves.

Reanchor at the latest candidate, discard earlier candidates, and wait the normal
80 ms prebuffer before resuming output. This deliberately sacrifices earlier
unplayed audio to recover near the arriving stream. It does not reconstruct
missing sound, increase the fixed jitter buffer or establish absolute audio age.
The existing `resynchronizations` metric counts the transition. A forward jump
uses the same reset helper. Recovery state is constant-sized and confined to the
existing receiver worker; the real-time renderer is unchanged.

The 320 ms gate follows the current reorder capacity; both that gate and the
20 ms progress requirement remain tunable engineering policy, not established
product quality thresholds. Missing source timestamps mean a sufficiently paced
old backlog cannot be distinguished perfectly from resumed capture. A future
sample-timeline protocol and clock-drift correction remain architecture work.

## Validation

The capture-pause regression was run against the previous implementation and
failed before the change. Added coverage includes a stale burst, duplicates,
out-of-order candidates, rejection of already played audio and UInt32 wraparound.
Existing tests cover ordinary late rejection, concealment, worker stalls, forward
resynchronization, bounded storage and encrypted transport integration.

After the fix, `swift test` passed **102 tests**: 91 RelayCore XCTest cases,
7 encrypted-transport XCTest cases and 4 Swift Testing security cases. Both the Mac
and physical-iPhone application builds passed. These checks establish implementation behavior,
not physical-device listening quality.

Device build identity: `render-ring-starvation-recovery-20261118`.
The device check must distinguish two outcomes: recovery after an intentional
pause/resume, and uninterrupted playback during a long continuous stream. Passing
one does not establish the other. Compare media lateness, skipped deadlines,
resynchronizations, renderer underruns and audible output on the same network.

The preceding [delivery investigation](media-delivery-scheduling.md) found major
improvement on 5 GHz with unchanged apps, but the user still reported long-run
breaks. That result remains unresolved and is not retroactively credited to this
recovery change.
