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
