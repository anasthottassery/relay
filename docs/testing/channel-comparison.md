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
