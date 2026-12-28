# Locating gaps in live audio

## 1. Separate local scheduling from the transport

The [four device trials](video-sync-24ghz-20261227.md) had long callback
gaps even when writing PCM took less than a millisecond. Missing IP timestamps
prevented distinguishing an idle socket from an iPhone media worker that
could not run. The existing 5 ms playout timer gives a second observation
on that same serial worker. No polling task or extra packets are needed.

```mermaid
flowchart LR
  C[Mac capture] --> Q[Bounded queue] --> S[First fragment send]
  S --> L[Last local completion]
  S -. DTLS .-> F[iPhone fragment callback]
  T[Existing playout tick] --> M[Compare gaps on receiver queue]
  F --> M
  F --> A[Assembly] --> D[Deadline] --> R[Render]
```

Read `snapshot.counters.lastMediaStream` in each endpoint's metrics export.
This optional object replaces the previous stream at publication. Existing
connection totals still aggregate multiple streams. Each media worker owns
its own [monitor](../../RelayCore/Sources/RelayCore/RelayMediaMonitor.swift).
A manual export or stop publishes a value snapshot. The collector resets it
on a new run. Older reports have no object. Match the two stream IDs before
comparing sequence numbers. Local durations are in nanoseconds.

| Field under timings | Definition |
| --- | --- |
| queueWait | Mac admission to dequeue, including submissions subsequently denied a grant. Packets evicted before dequeue have no sample. |
| captureToDequeue | Oldest contributing capture callback to dequeue for a valid local timestamp. |
| submissionInterval | Between first fragment submissions of successive admitted PCM packets. |
| localSendCompletion | Before the first send through the last local completion callback, including failures. Outstanding work at stop is excluded. This does not establish receipt. |
| receiverTickInterval | Between enabled iPhone timer callbacks. Includes scheduling and media worker delays. |
| longGapWithoutTick | For each active gap over 100 ms between correctly framed stream fragments, longest continuous segment with no observed timer tick, including both edges. |

The fragment check precedes freshness and reassembly. It excludes echo traffic,
pauses and probing. A 120 ms fragment gap with 5 ms tick progress points toward
a lack of delivered callbacks despite a responsive timer. A 120 ms gap with
no ticks is consistent with a worker or system stall. Neither proves where
the network lost time. Use the Mac sequence numbers to check for a concurrent
submission gap. Never subtract uptimes from the two hosts.

Counts cover the full stream. The first 128 diagnostic incidents contain
only labels, sequence or grant IDs and local durations. `omittedIncidents`
counts further events. `fragmentGap` and `submissionGap` identify the first
packet after a gap, `slowCompletion` the packet whose callbacks took over
100 ms. `emptyRun` marks the first sequence after six consecutive whole
deadline misses have been observed, including warmup, before repairs.
The 100 ms threshold selects evidence only. It never drives playout.

The sandboxed Mac app also emits numbered `Media diagnostics` chunks on
disconnect, with the same stream ID. Use the file if the log is incomplete.
No audio, keys, address or device names enter this diagnostic block.

Run `swift test --package-path RelayCore --filter 'RelayMediaMonitorTests|RelayMediaSendQueueTests|RelayDatagramMediaTests|RelayPipelineTimingTests'`.
The first pass had 22 passing tests, including a real DTLS loopback and
virtual 120 ms gaps with both 5 ms and 120 ms tick gaps. The transport
fixture exercises the local stack. It cannot measure radio conditions.

## 2. Follow the grant in both directions

On the iPhone, `grantIssueInterval` measures the ordinary grant cadence and
`grantLocalCompletion` measures elapsed time from the issuing tick until the
send callback for an ordinary grant or probe. Only one send can be outstanding.
On the Mac, `grantArrivalInterval` measures spacing between accepted ordinary
grants. The monitor starts a fresh interval after an observed pause or probe.
Gaps over 100 ms produce `grantIssueGap` or `grantArrivalGap` with the first
returning ID. Compare matching IDs. The Mac's `grantIDJumps` counts intervals
with skipped numbers, which can include reordering. A delayed callback can
produce a long interval even if the datagrams arrived on time.

The Mac classifies each failed stamp by the first failed predicate in
[RelayCaptureGrants](../../RelayCore/Sources/RelayCore/RelayMediaFreshness.swift).

| Count | Meaning at submission |
| --- | --- |
| missingCapture / futureCapture | No capture timestamp or one later than local dequeue time |
| expiredCapture | Source is at least 80 ms old, even if queue wait is shorter |
| noGrantYet | No accepted grant or probe yet |
| awaitingGrantAfterProbe | A probe cleared the usable grants |
| noGrantBeforeCapture | Every retained grant arrived after capture |
| expiredGrant | Most recent eligible grant reached 300 ms since Mac receipt |

These seven counts sum to the stream's failed stamps. Compare with
`senderWithoutFreshGrant` only for a single-stream connection. The overlapping
`rejectedWhilePaused` subset reflects the Mac's last processed listening
status, which can lag the phone. It never changes admission. A `start.*`
incident opens a streak of one cause. It carries the first rejected sequence
and latest received ID, which can be newer than the eligible one. The
`firstSubmissionAfterRejection` marker carries the first actual ID used
when sending resumes. Do not infer exact dropped counts by subtracting
sequence numbers. A queue eviction can also skip a sequence.

Run `swift test --package-path RelayCore --filter 'RelayGrantDiagnosticsTests|RelayGrantInterruptionTests|RelayMediaFreshnessTests|RelayMediaGrantTests|RelayDatagramMediaTests'`.
All 25 checks passed. They include the exact 80 and 300 ms edges, old IDs
after probing, pause overlap and an encrypted stream with six consecutive
expired captures followed by one fresh packet.
