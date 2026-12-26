# Keeping iPhone audio delivery on time

## 1. Separate wait time from work

The iPhone 13 report B34C3BD3 on `late-pcm-repair-v1` covered 33,952 handoffs
with Video sync, 48 kHz stereo and headphones. Eight handoffs exceeded 20 ms.
The longest took 103.43 ms. A stop in delivery that long spans about ten
10 ms packets. The old timer included diagnostics but could not identify
the cause. Those counters do not establish that all 25 underruns came from
the app.

The DTLS player measures elapsed iPhone uptime at these boundaries. Read
`snapshot.counters.pipelineTimings` in the exported report.

| Field | Scope |
| --- | --- |
| `audioPlaybackEnqueue` | Entry to return from the serial handoff for one valid output, before recording this timing |
| `audioPlaybackQueueWait` | Entry until the writer begins, including dispatch overhead |
| `audioPlaybackPCMWrite` | Ring write including validation, copy and publishing the cursor or refusing overflow |
| `audioPlaybackObservation` | Each actual diagnostic sample including route queries and reporting, excluding recording this duration |

Compare sample counts before comparing tails. Bucket boundaries are inclusive.
Sum buckets 4 through 8 (zero-based) for samples over 20 ms. Maxima can
belong to different calls. Never add those maxima or infer lip-sync from them.
The older TCP diagnostic path keeps its original aggregate timing.

Run `swift test --package-path RelayCore --filter 'RelayPipelineTimingTests|RelayPCMWriteTests'`.
The write fixture times 1,000 stereo writes after 20 warmups, with the render
work outside the measured region. Use the same host and build configuration.
The byte comparison checks channel order and storage wrap independently of
wall-clock performance.
