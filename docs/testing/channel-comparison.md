# Separating Wi-Fi delivery from playback timing

## 1. The cable observation on 31 December 2026

A listener reported smooth playback after connecting the iPhone by cable
and disconnecting both devices from Wi-Fi. Can the existing pipeline
deliver the same compact stereo format on time on a different path?

The phone and Mac reports matched by peer session and audio stream.
All 207 numbered Mac diagnostic chunks were present. The Mac recorded
its TCP control connection on `en7`. macOS associated that interface with
`AppleUSBNCM` during the session. This supports a USB network connection.
The historical report does not identify the separate UDP audio interface.
An attached cable by itself is never enough to infer which path carried
the audio. Interface numbers can also change between connections.

Both this report and the [previous normal channel 1 run](receive-scheduling.md#5-two-physical-runs-on-24-ghz)
show Video sync, compact 16-bit stereo, no channel copying, normal iPhone
receive order, the speaker, 5 ms audio I/O, 1,440 prime frames, 30–100 ms
deadline targets and a 400 ms grant limit. Both used the same phone
implementation label. The Mac launch and trial durations differed.
This is a retrospective comparison, with neither a controlled clip nor a
measured audio-to-picture offset.

| Whole-stream measurement | Earlier channel 1 | Cable observation |
| --- | ---: | ---: |
| Mac audio submission intervals | 10,682 | 7,844 |
| Submission gaps over 100 ms | 7 | 0 |
| Active iPhone fragment gaps over 100 ms | 245 | 0 |
| Longest request-to-callback wait | 317.927 ms | 18.377 ms |
| Grant arrival gaps over 100 ms on Mac | 310 | 0 |
| iPhone playback underruns | 4 | 0 |
| Slots without source samples after repairs | 986 / 10,760 | 41 / 7,878 |

**The ending matters.** The phone received 15,674 media datagrams. The
last assembly stall referenced sequence 7,836. The only long empty run
started at 7,837. The phone logged 17.8 seconds of unfinished recovery at the end.
Its session ran about 18 seconds longer than the Mac session. A callback gap needs another callback to close it,
so zero measured gaps cannot rule out terminal silence. We cannot tell
from the counters alone whether the user deliberately removed the cable.
Keep the 41 missed slots in the results.

The [offline replay](packet-spacing.md#3-replay-identical-fragments-with-two-schedules)
matched all 7,308 audio fragments in the bounded cable prefix. Its single
window of 3,654 packets had zero whole and partial misses at each of
five tick phases under either schedule. Replay excludes the ending.
The earlier channel 1 prefix had 151–156 whole misses over 2,502 packets
at iPhone spacing and zero at Mac spacing. The samples differ. Use each
window as a timing experiment on its own inputs.

**Decision.** The existing settings can carry on-time audio when arrivals
are regular. Preserve the audio format, playback clock and delay budget.
Treat channel selection as a way to vary the network during testing.
Relay must handle changing conditions without requiring a router setting
or cable. Record continuity, recovery and lip sync separately.

## 2. Change one variable during a channel comparison

The test asks whether the same Relay build behaves differently when
a router uses another 2.4 GHz channel. It cannot identify interference
from the channel number alone. A good result on another channel would
give us two real arrival patterns for regression tests. A poor result on
both would leave the shared path and device scheduling in scope.

### Verify the path

Build the [passive Mac sampler](../../scripts/relay-wifi-sample.swift)
before starting playback. It reads the associated interface without
requesting a network scan or printing a network name. Invoke it at the
start, middle and end of each stream.

```sh
mkdir -p .build
swiftc scripts/relay-wifi-sample.swift -o .build/relay-wifi-sample
.build/relay-wifi-sample
```

In a second terminal, inspect Relay's UDP counters during playback.
This command requires one running Relay process. It displays interface
names and byte counts, omitting the address column.

```sh
nettop -n -x -m udp -p "$(pgrep -x Relay)" -L 2 -J interface,bytes_in,bytes_out |
  awk -F, '$2 ~ /^[a-z]+[0-9]+$/ && $4 ~ /^[0-9]+$/ { print $2, $3, $4 }'
```

Check that outgoing bytes are growing on the sampled Wi-Fi interface.
With multiple active interfaces or no matching row, label the path
unverified. Check the phone's band separately. The Mac's association
cannot establish which band the phone used. A USB connection for reading
reports or Wi-Fi debugging in Xcode cannot establish the media path.

### Run the comparison

1. Use the same Mac sender and iPhone build, normal receive order,
   Video sync, Compact Wi-Fi audio and the same output route. Keep the display
   awake, positions fixed and test devices on the same 2.4 GHz radio.
   Avoid builds, active network scans and report transfers during audio.
2. Make a fresh connection on channel 1 at 20 MHz. Play the same
   60 seconds of dialogue without pausing. Stop Sharing in the Mac
   window, then disconnect. Record perceived breaks and sync independently.
3. Only with the router owner's agreement, change the 2.4 GHz channel
   alone, for example to 6 or 11. Wait for both devices to rejoin.
   Verify the actual channel and width. Repeat the same trial. For
   stronger evidence, repeat the second channel, restore the original
   setting and run channel 1 again. An automatic selection may return
   on another channel. Record what happened.
4. [Pair each stream](transport-timing.md#4-repeat-the-physical-measurement)
   and check receiver settings before comparing. Normalize missed
   source slots, callback gaps and underruns per 10,000 playout slots.
   Compare individual trials and [replay each prefix](packet-spacing.md#3-replay-identical-fragments-with-two-schedules)
   independently. Never count duplicate exports as separate runs.
5. Keep listening results and timing measurements separate. Measure
   [display offset](lip-sync-fixture.md) if a numerical sync result is
   needed. A single pair is exploratory. Never label an unmeasured
   channel or a replay of another session as a physical network trial.

## 3. Channel 1 baseline on 1 January 2027, local time

The Mac used the same Debug app built for the receive scheduling test.
CoreWLAN sampled channel 1 on 2.4 GHz at 20 MHz throughout the check.
The three in-session readings ranged from −74 to −70 dBm, with noise
reported at −97 dBm. Relay's UDP bytes sent on the Wi-Fi interface rose
from 302 to 8,301,190 between samples. TCP used that interface as well.
Only the Mac's band was measured independently.

The listener heard frequent breaks with dialogue still in sync. The
report identifies **Headphones** on the iPhone. Use the same headphones
and clip on the comparison channel. The earlier speaker sessions provide
context only. No numerical lip-sync or audio-fidelity measurement was made.

The two phone exports agreed on stream and media events. They match
the Mac session and all 220 report chunks. The phone reported one
active interval, normal receive order, Video sync, 48 kHz stereo,
16-bit compact transport without channel copying, 5 ms audio I/O,
1,440 prime frames, 30–100 ms deadline targets and 400 ms freshness
grants. The receiver scheduled 6,202 ten-millisecond audio slots.

| Baseline metric | Count | Per 10,000 scheduled slots |
| --- | ---: | ---: |
| Active fragment gaps over 100 ms | 80 | 128.99 |
| Empty slots after repairs | 433 | 698.16 |
| Partial slots after repairs | 100 | 161.24 |
| Playback underruns | 4 | 6.45 |
| Backlog recoveries | 4 | 6.45 |

Of 641 initially concealed slots, 48 already had some source audio.
Whole repairs restored 102 and tail repairs moved 58 to partial, leaving
433 empty (6.98%). Six partial repairs left 48 − 6 + 58 = 100 partial
slots. Consecutive empty slots can belong to the same audible break.

There were four Mac submission gaps over 100 ms. The phone issued
grants with no intervals that long. The Mac saw 123 such grant gaps
and withheld 153 audio packets without a fresh grant. The longest
request-to-callback wait on the phone was 284 ms.

In the bounded prefix, 37 of 42 qualifying audio gaps had multiple
IDs within 5 ms of return. Of the 40 gaps with eligible grant pairs,
26 also showed compressed grant delivery. Replay kept ten contiguous
windows totaling 1,866 packets. Mac timing gave zero misses across
five phases. Phone timing gave 122–129 whole misses and one to three
partial misses before repairs. These counts describe the windows only.

The sampler compiled with warnings treated as errors and confirmed
channel 1 after the run. This baseline alone cannot establish whether
changing the router channel helps.

## 4. Channel 11 compared with channel 1

On 1 January 2027 we changed only the router's fixed 2.4 GHz channel
from 1 to 11 for the second trial, then restored 1. The Mac confirmed
20 MHz on both channels. Channel 11 signal readings were −78, −78 and
−72 dBm. The Mac's UDP send counter for Relay on that Wi-Fi interface
rose from 302 to 8,678,600 bytes. The phone's band was requested separately and is
absent from the reports. Use the channel numbers as Mac observations.

The same Mac process ran both trials. All 220 Mac chunks matched the
phone stream in the second trial. Peer session IDs also agreed within
each run. The 25 receiver configuration fields matched across trials,
including normal receive order and headphones. Both used Video sync,
48 kHz stereo, compact 16-bit transport, 30–100 ms deadline targets and
a 400 ms grant limit. Both reported 19.19 ms output latency, which
covers only one part of the path. The listener reported **frequent breaks and dialogue
in sync on both channels**. No objective A/V offset or acoustic quality
measurement was made.

### Compare the full streams

A slot is 10 ms of scheduled audio. Count slots with no original audio
and those with some original audio separately after repair. Both can
sound interrupted. An empty slot may contain predicted sound. Multiple
consecutive slots can belong to a single audible break.

| Measurement | Channel 1 | Channel 11 |
| --- | ---: | ---: |
| Scheduled slots | 6,202 | 5,776 |
| Empty slots after repairs | 433 (6.98%) | 307 (5.32%) |
| Partial slots after repairs | 100 (1.61%) | 157 (2.72%) |
| Empty or partial slots | 533 (8.59%) | 464 (8.03%) |
| Long fragment gaps per 10,000 slots | 128.99 | 122.92 |
| Playback underruns per 10,000 slots | 6.45 | 6.93 |
| Recoveries per 10,000 slots | 6.45 | 5.19 |
| Runs of 6+ empty slots per 10,000 post-warmup slots before repairs | 74.61 | 42.21 |
| Mean wait for a callback in long gaps | 151.38 ms | 141.12 ms |
| Mean recovery to fresh output | 522.48 ms (4 events) | 169.99 ms (3 events) |

Channel 11 had 543 initially concealed slots, including 121 partials.
Whole repairs restored 76 and tail repairs moved 39 to partial. Three
partials became complete. That leaves 543 − 121 − 76 − 39 = 307 empty
and 121 + 39 − 3 = 157 partial. The phone recorded 24 long empty runs
across 5,686 post-warmup slots. Both streams had four underruns. Use the counts
to understand the denominators. Treating each slot as an independent
trial would exaggerate confidence.

The phone saw 71 active fragment gaps over 100 ms on channel 11,
compared with 80 on channel 1. The Mac had four such submission gaps
on each channel. The phone issued grants without any gaps that long
in either run. The Mac saw 130 long grant arrival gaps on channel 11
and 123 on channel 1. It withheld 75 packets without a fresh grant on
channel 11 and 153 on channel 1.

### Replay each bounded prefix separately

Channel 11 had 47 matching long receiver gaps with at most 20 ms
between the same submissions at the Mac. In 41 cases multiple audio
IDs arrived within 5 ms of the return. In 35 of 47 covered gaps,
[return messages also arrived in bursts](receive-scheduling.md#4-did-the-phone-keep-sending-during-each-audio-gap).
The Mac submitted one matched pair 8.998 ms apart. Their iPhone
callbacks were 229.055 ms apart.

| Replay at five tick phases | Channel 1 | Channel 11 |
| --- | ---: | ---: |
| Eligible windows | 10 | 6 |
| Matched complete packets per phase | 1,866 | 1,210 |
| Whole and partial misses at sender spacing | 0 | 0 |
| Whole misses at receiver spacing | 122–129 | 64–65 |
| Partial misses at receiver spacing | 1–3 | 0–1 |

Each replay holds its own packet membership fixed. The prefixes cover
different windows and exclude discontinuities. No phase is another
listening trial. Within each trace, receiver timing alone reproduced
misses before repair. The experiment cannot locate the delay at a
specific radio, access point or operating-system queue.

## 5. Return to channel 1 and engineering decision

**Switching channels did not resolve the audible breaks.** The Mac
rejoined channel 1 at 20 MHz after the test. The listener again heard
frequent breaks with dialogue in sync. During the return run the Mac
sampled −75, −72 and −73 dBm. Relay's UDP send count on the Wi-Fi
interface grew from 302 to 9,134,183 bytes. All 220 Mac chunks matched
the phone stream. The same 25 configuration fields agreed across all
three trials, including the headphone route.

| Active playback | Channel 1 first | Channel 11 | Channel 1 again |
| --- | ---: | ---: | ---: |
| Scheduled 10 ms slots | 6,202 | 5,776 | 5,687 |
| Active fragment gaps over 100 ms | 80 | 71 | 78 |
| Gaps per minute of scheduled audio | 77.4 | 73.8 | 82.3 |
| Empty slots after repairs | 6.98% | 5.32% | 4.43% |
| Partial slots after repairs | 1.61% | 2.72% | 1.58% |
| Empty or partial slots | 8.59% | 8.03% | 6.01% |
| Playback underruns | 4 | 4 | 4 |
| Recoveries reaching fresh output | 4 | 3 | 2 |
| Mean recovery to fresh output | 522 ms | 170 ms | 135 ms |

The last run had one active interval and ended paused. Of 150 sender
rejections, 105 were recorded with listening paused. Omit those from
active-path analysis. The receiver's 5,687 scheduled slots included
418 concealed slots, 59 of them partial. After 70 whole repairs,
37 tail repairs and six partial repairs, 252 were empty and 90 partial.
The table divides active gap counts by scheduled slots and multiplies
by 6,000. These are delivery events, not audible break counts.

The channel 1 empty-slot rate moved by 2.55 percentage points across
its two runs. The initial difference between channels was 1.67 points.
Calculate differences before rounding. Channel 11 produced fewer long
gaps per scheduled minute in this sample, but its empty-slot rate
fell between the channel 1 results. Time, signal and network activity
varied. With only one channel 11 trial, different endings and no
independent phone channel measurement, we cannot rank channels or
rule out interference. Do not ask users to change router settings.

### What to investigate next

In the last run, 37 of 53 covered audio gaps also showed compressed
return pairs. Replay kept 1,853 packets in 11 windows. Sender timing had
zero misses and receiver timing had 49–56 whole and zero to one partial
misses across five phases. In the [fixed handoff experiment](receive-scheduling.md#3-replay-a-faster-burst-against-the-original-deadlines),
collapsing the first 5 ms of each burst brought 0–1 additional packets
in on time on the first run, zero on channel 11 and one on the return run.

Keep the existing quality and timing settings. The next useful question
is how much usable audio Relay misses **after delivery returns**. Measure
the first returning fragment, the first complete fresh packet and the
first handoff with source samples on the same receiver clock. Separate
ordinary gaps from those requiring a freshness probe. The current
recovery means cover just nine events across three runs, while the
spacing replay assumes fresh input. Neither establishes how many
missing slots a change to recovery could actually prevent.

Verification used 23 Release tests for packet spacing, replay, paired
timings and video comparisons. Repeating `--media-timing` and
`--replay-spacing` reproduced all six saved summaries byte for byte.
The router was verified back on channel 1 at 20 MHz after playback.
No product code or audio settings changed.
