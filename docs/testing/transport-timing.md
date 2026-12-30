# Locating gaps in live audio

See the [first paired 2.4 GHz timing report](transport-timing-20261228.md)
for a physical example of the counters below.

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

## 3. Distinguish probing from the return of usable audio

`recovery-timing-v1` keeps the same state transitions and adds observations.
On the iPhone the first satisfied condition labels each recovery. A gap of
at least 450 ms since assembly wins a tie (`assemblyStall`), followed by
120 ms since a stale fragment with no new complete packet (`staleFragments`),
then three expired real outputs (`expiredOutputs`). Their counts should sum
to `backlogRecoveries` on a single-stream connection. The incident sequence
is the most recent complete packet, when available.

| Timing | Start and end |
| --- | --- |
| slowEchoAge | Issue to reply for a matching probe outside the current 100 or 200 ms acceptance window, still within the 400 ms lifetime |
| acceptedEchoAge | Issue of the specific successful probe to receipt of its echo |
| probing | Trigger to first accepted echo, including earlier attempts |
| echoToAssembly | Accepted echo to first fresh complete assembly |
| echoToFreshOutput | Accepted echo to first valid real or partially retained output at the handoff freshness check |
| recoveryToFreshOutput | Trigger to that same handoff. This excludes the time leading up to the trigger and the audio device's output latency. |
| unfinishedRecovery | Trigger to pause, stop or replacement before a fresh output |

A stale echo after a new recovery can count as `unmatchedEcho`. A missing
reply has no age sample. Mac `echoBusy` counts probes while another reply
is in flight. `echoSubmitted` counts attempted replies. Completion at the
local socket cannot prove the phone received the echo.

Compare `endedWhileProbing` and `endedBeforeFreshOutput` separately. An
interrupted episode never contributes a successful handoff duration.
The probe timer continues through recovery, while ordinary interval
measurements restart at the reset. Do not add histogram maxima from
different events or interpret the totals as audible silence.

Run `swift test --package-path RelayCore --filter 'RelayRecoveryDiagnosticsTests|RelayMediaFreshnessTests|RelayDatagramMediaTests'`.
The controlled case deliberately delays a first probe beyond 100 ms, then
accepts the second at 100 ms, measures 250 ms in probing and observes the
first usable output 310 ms after the trigger. A real encrypted loopback also
stalls capture, probes and returns fresh sequence 2 on the same connection.

## 4. Repeat the physical measurement

Keep the [previous test conditions](video-sync-24ghz-20261227.md). Use the
same instrumented version on both devices and one stream per connection.
Play a minute without pausing. Stop Sharing in the Mac window, then disconnect
so the Mac finalizes its metrics. The phone can save two copies of the same
session. Use its Stop Sharing export once. Raw reports stay outside Git.

```sh
swift run --package-path RelayCore relay-metrics-compare --media-timing phone.json mac.json
```

If direct access to the Mac app's container is unavailable, run these
commands promptly after disconnect. Preserve the NDJSON format.

```sh
mkdir -p .build
/usr/bin/log show --last 10m --style ndjson \
  --predicate 'subsystem == "mdat.Relay" AND category == "Transport" AND eventMessage BEGINSWITH "Media diagnostics "' \
  > .build/relay-timing.ndjson
swift run --package-path RelayCore relay-metrics-compare --media-timing phone.json .build/relay-timing.ndjson
```

The [comparison command](../../RelayCore/Sources/RelayMetricsCompare/MediaTimingComparison.swift)
checks stream identity and rejects missing or conflicting chunks. It reports
the number of sampled fragment gaps with over 20 ms of absent timer progress.
This descriptive threshold spans four nominal ticks. It does not control
playback. Both matching counts use the exact sequence number returning after
a gap. A delayed send can also be the first after a rejection, so these
counts can overlap. Inspect omitted incident counts before using a negative
match as evidence. Gaps interrupted by reset have no returning fragment
in that interval.

Run `swift test --package-path RelayCore --filter MediaTimingComparisonTests`
to check both input formats, reversed chunk order, incomplete or conflicting
logs, differing streams and distinct local clock origins.

## 5. Validate the diagnosis with an injected delay

Run the following test on a Mac. It uses the real grant and timer code
over encrypted loopback. The only held callback is in the test target.

```sh
swift test --package-path RelayCore --filter testHeldReceiverWorkerLeavesDifferentEvidenceThanStoppedCapture
```

In the first interval the source sends packet 2 while the receiver's
output handler waits on a semaphore. After the Mac reports local completion,
the test waits another 135 ms and releases the receiver. In the next interval
the same receiver runs freely and the test holds the source for 160 ms before
packet 3. Both intervals exceed 100 ms with no new fragment callback. The
first must delay ordinary grant issuance. The second must leave evidence
of a gap at Mac submission.

| Same DTLS connection | Run 1 | Run 2 | Run 3 |
| --- | ---: | ---: | ---: |
| Longest time without a tick during the receiver hold | 142.74 ms | 142.74 ms | 142.76 ms |
| Longest time without a tick during source silence | 6.02 ms | 5.81 ms | 5.87 ms |

This validates the distinction for two known interventions. It also shows
how a late grant can be a consequence of a stalled receiver. Radio conditions
and a physical iPhone remain separate experiments. For an unchanged-playout
check run `bash scripts/compare-playout-revisions.sh 2a2c394 9c7b19d`. All
three render and timing digests matched. The replay excludes socket worker
scheduling, physical audio hardware and any measurement overhead there.

## 6. Compare both directions before blaming audio processing

The same `--media-timing` command now shows the complete stream before
the retained incidents. In a busy run the first 128 incidents can fill
before the worst stall. The full histograms are still available.

- Compare Mac PCM submission intervals with active fragment gaps at the
  phone. A PCM packet may span several fragments. Do not subtract the counts.
- For each fragment gap over 100 ms, check the longest time without an
  iPhone timer tick. The count over 20 ms includes gaps omitted from the
  incident list. A missing or mismatched sample count cannot show that
  the worker stayed responsive.
- Compare ordinary grant issues on the phone with accepted grant arrivals
  on the Mac. These small messages travel back over the same DTLS session.
  Many intervals at most 1 ms on receipt alongside long gaps, despite
  well-spaced issues, are evidence of uneven delivery in the reverse
  direction. These histograms cannot identify where the delay occurred.
  Pauses, probes and skipped IDs can affect the two denominators.

The counts come from endpoint-local clocks and existing stream summaries.
Missing timing data stays unavailable. No app, clock, timer or packet
format changes are needed. Run
`swift test --package-path RelayCore --filter MediaTimingComparisonTests`
to check the 1, 20 and 100 ms boundaries, pause reset and incident cap.
