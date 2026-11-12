# Screen-off playback investigation

**Latest result:** the hardware-budget correction did not improve the user's
screen-off test. The next report showed a constant 21.333 ms reported I/O duration,
342 local overflow chunks and completion processing gaps up to 163.93 ms. Live
playback now uses a [render-driven PCM ring](../architecture/render-driven-playback.md)
instead of AVAudioPlayerNode completion-led replenishment. The following sections
preserve the earlier hypothesis and its test procedure for learning; they are not
a claim that the hardware-budget experiment fixed screen-off audio.

## Observation and evidence, 2026-11-12

After `2d1c898`, the user reports substantially smoother Mac-to-iPhone audio while
the display is awake. Audio breaks up when the display sleeps and improves when
it wakes, even without unlocking. This validates an improvement, not the complete
wireless-headphone acceptance test. Screen-off playback is required for V1.

The installed plist already contains `UIBackgroundModes: audio`, and the player
holds an active `.playback` audio session. There is no deliberate stop-on-lock.
Keeping the display awake is not the proposed solution.

The saved iPhone run `F9429FC4-D4DB-4BE6-8669-139AA2EF9BB9` lasted 457.10 seconds
(connection duration). It contains 43,930 reassembled audio packets, 44,805 playout
outputs, 2,545 playback-queue overflow chunks, zero recorded underruns, zero audio
scheduling failures, 1,906 late packets, 646 expired reassemblies and 2,793 concealed
packets. The deadline worker skipped only 13 intervals. The run has no display-state
timestamps; its aggregates cannot identify exactly when each dropout occurred.

There are both delivery losses and a local playback scheduling problem to examine.
Regular deadline output does not prevent the downstream player queue filling.
Zero reported underruns does not prove continuous hardware output: completion
callbacks can refill the software queue after an output cycle already lacked data.

## Scheduling contract correction

The DTLS player's fixed 40 ms scheduling target was independent of hardware I/O
duration. This is unsafe when the output cycle is longer than the queued audio.
For example, at 48 kHz four 480-frame packets provide 1,920 frames, insufficient
for a 2,048-frame cycle. Refilling from asynchronous rendered-completion callbacks
cannot retroactively supply the missing 128 frames. This example explains the
code defect; the old report did not record the device's actual hardware duration,
so it is not proof that this was the specific cycle size during the user's test.

`RelayPlaybackSchedulingBudget` converts the observed I/O duration into wire-rate
frames, rounds up to whole packets, and adds two packets of refill margin. It
preserves the 40 ms base and the existing 120 ms maximum. A 2,048-frame cycle at
48 kHz therefore requires a 70 ms scheduling target. Small cycles retain 40 ms.
An unusually large cycle that cannot fit within the cap remains unsupported by
this policy; the cap must not silently become unbounded.

The two-packet margin is **PROVISIONAL**, subject to device measurements. Respecting
the actual render quantum and bounding queued memory are **LOCKED** requirements.
This corrects device scheduling; it does not increase the 80 ms network deadline
or solve late network arrivals, clock drift, or packet loss.

Pure regression tests cover a cycle larger than 40 ms, a small cycle, cap limits,
invalid/extreme durations and resampling between hardware and wire rates.

## iPhone integration and next device check

The DTLS player observes `AVAudioSession.ioBufferDuration` at startup and at most
four times a second while accepting playout data. This happens on the playback
worker, never inside an audio render callback. The effective scheduling target
is the larger of the existing controller target and the hardware-derived budget.
The largest observed requirement is retained until stream stop to avoid repeated
shrink/refill cycles when switching app states. The next stream starts fresh.
Reports show the effective target and count its increases. The 120 ms total
pending-plus-scheduled cap remains unchanged. Legacy TCP diagnostics retain their
existing adaptive behavior.

Three fixed-memory timing histograms separate the observations:

| Timing field | Meaning |
| --- | --- |
| audioHardwareIOBufferDuration | Sampled hardware I/O cycle duration; not processing cost or end-to-end delay |
| audioRenderCompletionInterval | Interval between processed player completion callbacks on the playback worker; batching can produce near-zero samples |
| mediaPacketArrivalInterval | Interval between complete reassembled audio packets; excludes synthetic silence |

All 94 shared tests passed: 83 core XCTest cases, seven transport XCTest cases and
four Swift Testing security cases. The signed physical-iPhone build passed.
These checks establish policy and build correctness, not a screen-off listening
result. The actual hardware duration during lock still needs the new report.

Use the same clip: listen awake for 20 seconds, turn the display off for 60 seconds,
then wake it for 20 seconds. Stop sharing and disconnect to save the report.
Compare audible continuity, actual I/O durations, effective scheduling target,
local overflow and late/concealed media. If local overflow improves but concealment
remains high, investigate media delivery separately. Do not relabel this as a
Wi-Fi fix or declare lock-screen playback complete until that run passes.

References:
- [Apple: actual I/O duration](https://developer.apple.com/documentation/avfaudio/avaudiosession/iobufferduration)
- [Apple: I/O cycles and preferred duration](https://developer.apple.com/documentation/avfaudio/avaudiosession/setpreferrediobufferduration(_:))
- [Apple: session preferences are hints](https://developer.apple.com/library/archive/qa/qa1631/_index.html)
- [Apple: playback during screen lock](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playback)
