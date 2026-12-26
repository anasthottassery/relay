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

## 2. Make the write proportional to bytes copied

A 10 ms stereo packet contains 480 frames × 2 channels × 4 bytes. Previously
the producer performed 960 individual unaligned Float loads and stores. The
received layout already matches the interleaved ring on supported devices.
A contiguous write takes one byte copy. A write crossing the physical storage
boundary takes two. A late repair uses one copy into its reserved slot.

The producer still checks capacity before copying. It publishes the updated
write index only after both pieces are present. The consumer cannot observe
a half-written packet. No new audio queue or additional delay is involved.
Neither the sample rate nor the resampler changes.

Three consecutive local Debug runs, 1,000 timed writes per run, on the same
Mac gave these results in microseconds. The fixture repeatedly reads one
cached payload. Very small numbers approach the timer resolution.

| Version | Median across each run | 95th percentile across each run |
| --- | --- | --- |
| Per-sample loop | 120.541, 120.500, 120.834 | 131.250, 129.625, 128.667 |
| Bounded copies | 0.167, 0.167, 0.250 | 0.541, 0.583, 0.750 |

These timings cover the write alone. The iPhone handoff also includes queue
scheduling, and the radio can still stall independently. The byte test uses
mono and stereo at 44.1 and 48 kHz, nonzero byte offsets, signed zero and NaN
bit patterns. The late-repair, ring, onset, clock recovery and Video sync
tests also passed (19 tests). The simulated first read remained 53.3 ms at
256 frames and 64.0 ms at 1,024 frames.

## 3. Keep diagnostics off the writer

`playback-handoff-v1` assigns each operation to one of three owners.

```mermaid
flowchart LR
    N[Receiver deadlines] --> W[Serial PCM writer]
    W --> R[Existing render ring]
    R --> A[Audio callback]
    W -. Coalesced sample request .-> C[Player control queue]
    C --> S[Audio session and report]
    R -. Atomic counters .-> C
```

The old path called `observe` before returning from a synchronous enqueue.
An unusually slow audio-session query could therefore delay the next packet
and late repair. The new [writer](../../RelayIOS/Relay/RelayIOSPlaybackWriter.swift)
keeps normal writes, late repairs and discards ordered. The receiver still
waits for the write itself. Dispatching every packet asynchronously could
hide stalls by accumulating old packets, damaging video sync.

At most once per 250 ms of arriving PCM, the writer signals a dispatch source.
The [control queue](../../RelayIOS/Relay/RelayIOSLiveAudioPlayer.swift) samples
the latest ring and route state. Multiple pending requests collapse into one.
There is no idle timer. An observation now samples occupancy when the control
queue runs, so small differences in sampled mean occupancy can come from
sampling phase. The writer still records fixed-size timing summaries under
the metrics lock. The audio callback never takes that lock.

The receiver pauses or stops before engine teardown. Detaching the writer
cancels pending requests. The callback also checks ring identity so a queued
sample for an old stream cannot update a new stream. The control queue records
a final snapshot after the engine stops and before releasing its session.
A slow query can still delay a control operation such as report export.

### Verify the separation

Run [RelayPlaybackWriterTests](../../RelayIOS/RelayTests/RelayPlaybackWriterTests.swift)
in the RelayIOS scheme. One test holds an observation open while the writer
publishes three deadlines and repairs a missing packet. It verifies a 1,440-frame
first prime, expected PCM and zero underruns before releasing the observer.
The other test blocks a queue while ten sample requests arrive, checks they
coalesce, and verifies detach, reattach and discard. These are deterministic
checks of ownership. They do not model iPhone scheduling or Wi-Fi conditions.

For the device comparison keep the same headphones, output level, clip,
positions and 2.4 GHz network. Record one fresh Video sync stream per report.
Check dialogue at the beginning and end, including a minute with the display
off. Stop sharing and compare with B34C3BD3.

- Compare the fraction of handoffs above 20 ms, queue wait, copy time, observation
  duration, underruns per 10,000 slots and the [remaining missed slots](late-pcm-repair.md).
- The baseline had 8 handoffs above 20 ms, 25 underruns and 7 recoveries for
  33,952 slots. Its initial and maximum network targets were 30 and 100 ms,
  I/O was 5 ms and first prime was 1,440 frames. Keep these policies unchanged.
- A shorter enqueue time alone cannot establish lip-sync or eliminate network
  stalls. Check the [sync clip](lip-sync-fixture.md) if dialogue timing changes.
