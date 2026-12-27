# Video sync on 2.4 GHz · 27 December 2026

**Result.** In both adjacent pairs the current receiver B missed more whole
audio slots than A. The listener reported frequent breaks and good dialogue
sync on all four trials. Neither receiver met the continuity goal. Keep the
sync policy fixed. These trials justify investigating the regression signal
but cannot assign its cause to the receiver change.

## Procedure and exclusions

We followed the [paired procedure](controlled-video-comparison.md) using
the same running Mac sender (`speaker-onset-v1`, system audio tap). The
iPhone 13 used fresh development signatures on builds from A (`9c389a1`,
`late-pcm-repair-v1`) and B (`d4f0af7`, `playback-handoff-v1`). Each
trial started a new session. B remained installed after trial 4.

- The requested conditions were the same 60-second dialogue segment, same
  positions, both endpoints on 2.4 GHz and iPhone display awake. The Mac
  reported channel 1, 20 MHz, low power mode off. Signal readings are single
  Mac samples. The reports cannot independently verify the iPhone band, clip,
  screen state or exact positions.
- All four iPhone exports confirmed Video sync, headphones, 48 kHz stereo,
  480 frames per packet, 5 ms session I/O, 1,440 frames at first prime,
  the 30–100 ms adaptive target and the 400 ms grant bound.
- We excluded one session with two listening intervals that ended paused,
  and a short restart with only 62 scheduled slots and two intervals. Both
  remain in the local data. Each accepted trial had one interval and a
  distinct session ID matching a Mac control summary. Stop Sharing and
  Disconnect each saved a copy. We used the earlier export and verified
  identical stream slot totals and media events in the later copy.
- Mac capture intervals spanned 61.96, 65.73, 66.62 and 63.93 seconds.
  Capture includes time around the clip. Scheduled slot counts also vary
  during recovery. We compare rates, preserving the denominators below.

## Results

A whole miss is a scheduled 10 ms slot with no original audio remaining
after late repair. A partial slot still contains some original samples.
These counts cannot establish the number or duration of audible breaks.

| Trial | Receiver | Mac signal | Slots | Whole after repair | Partial after repair | Underruns | Recoveries |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | B, current | −74 dBm | 5,344 | 627 (11.73%) | 74 | 34 | 14 |
| 2 | A, earlier | −74 dBm | 5,641 | 538 (9.54%) | 91 | 24 | 13 |
| 3 | A, earlier | −76 dBm | 6,334 | 527 (8.32%) | 146 | 25 | 9 |
| 4 | B, current | −74 dBm | 5,517 | 948 (17.18%) | 71 | 29 | 17 |

The paired scorer passed all checks. Positive differences mean B had more
events per 10,000 scheduled slots. Only the last column excludes warmup.

| B minus A | Whole | Partial | Underruns | Recoveries | Runs of ≥6 empty slots before repair |
| --- | ---: | ---: | ---: | ---: | ---: |
| Trial 1 minus 2 | +219.55 | −22.85 | +21.08 | +3.15 | +16.15 |
| Trial 4 minus 3 | +886.31 | −101.81 | +13.10 | +16.60 | +51.41 |

Giving each trial equal weight, the mean whole-miss rates were **14.46% on B**
and **8.93% on A**. The mean paired difference was **+5.53 percentage points**.
The individual differences were +2.20 and +8.86 points, calculated before
rounding. B had fewer partial misses, but even combining partial and whole
misses leaves B worse in both pairs. The ordering balances a linear time
trend. Two pairs do not control changing radio conditions or isolate a
particular code change. Consecutive missed slots belong to bursts and cannot
be treated as thousands of independent trials.

## Engineering decision

Preserve the current latency settings. The listener's assessment of dialogue
sync is the guardrail here. We did not record an acoustic or video offset.
Do not promote B as a continuity improvement. Reverting to A alone would
still leave frequent audible failures. Before changing buffering or grant
expiry, locate the long gaps between the Mac capture and the iPhone writer.
The [transport and recovery analysis](grant-interruptions.md#physical-trials-on-24-ghz--27-december-2026)
compares the four sender and receiver summaries.
