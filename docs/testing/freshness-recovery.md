# How much time passes before fresh audio returns?

## 1. What the three channel trials already tell us

A grant lets the iPhone bound how old a packet could be using only its
own clock. The Mac can use only a grant that arrived by the start of
capture. A probe invalidates the grants and asks for an echo before
ordinary grants restart. See the [rules and counterexamples](grant-interruptions.md)
and the [channel trials](channel-comparison.md#5-return-to-channel-1-and-engineering-decision).

On the iPhone the [freshness policy](../../RelayCore/Sources/RelayCore/RelayMediaFreshness.swift)
may start a probe after a 450 ms assembly stall, 120 ms of stale
fragments without a fresh assembly, or three expired source outputs.
Video sync gives recent assemblies up to 100 ms to rescue the output
expiry case. Hard stalls take priority. A gap over 100 ms is a separate
diagnostic threshold. It does not itself start a probe.

| Full stream | Channel 1 | Channel 11 | Channel 1 again |
| --- | ---: | ---: | ---: |
| Active gaps over 100 ms | 80 | 71 | 78 |
| Output expiry rescue attempts → fresh / escalated | 6 → 5 / 1 | 2 → 0 / 2 | 6 → 4 / 2 |
| Probes started for expired outputs / stale fragments / assembly stall | 3 / 1 / 0 | 3 / 0 / 0 | 2 / 0 / 0 |
| Completed recoveries | 4 | 3 | 2 |
| Start to accepted echo, total ms | 1,191.08 | 132.56 | 98.71 |
| Echo to first fresh assembly, total ms | 769.61 | 280.20 | 105.84 |
| First assembly to fresh handoff, total ms | 129.22 | 97.20 | 65.69 |
| Start to fresh handoff, total ms | 2,089.92 | 509.96 | 270.24 |
| Mac withheld while awaiting a grant after a probe | 112 | 11 | 8 |

**Read the totals by phase.** Across nine completed recoveries, 1.422 s
went into probing, 1.156 s into getting the first complete packet after
the echo, and 0.292 s into reaching a fresh handoff after assembly. The
first run dominates the total. The final phase averaged 32.5 ms, close
to the existing 30 ms startup target with a 5 ms tick. Handoff precedes
hardware output. None of these times measures lip sync.

To reproduce, pair the [matching exports](transport-timing.md#4-repeat-the-physical-measurement).
Use whole-stream counts and nanosecond totals. For each stream, every
start had one accepted echo, one first assembly and one fresh handoff.
No episodes were interrupted. The totals satisfy
`probing + echoToFreshOutput = recoveryToFreshOutput`. Subtract
`echoToAssembly` from `echoToFreshOutput` only on this complete cohort.
Never subtract independent maxima or average the three trial means.
The first run omitted 11 phone incidents, so a list of individual
incidents cannot establish complete coverage.

The three runs had 229 long gaps. They need not each have a recovery
and a recovery need not start at a long gap. The old trace lacks the
first usable handoff after each ordinary return. Counting all withheld
packets as lost speech would also include the Mac clearing old grants
during probes and 105 rejections while paused in the last trial. There
is no basis here for relaxing a grant limit or adding playback delay.

Baseline verification passed 25 Release tests with
`swift test --package-path RelayCore -c release --filter 'RelayMediaFreshnessTests|RelayGrantInterruptionTests|RelayRecoveryDiagnosticsTests|RelayGrantDiagnosticsTests'`.

## 2. Measure what happens after traffic returns

The Debug iPhone build `video-return-timing-v1` adds one bounded
[observation window](../../RelayCore/Sources/RelayCore/RelayReturnWindow.swift)
on the existing receive queue. It uses the receiver's existing uptime
readings. There are no additional timers, packets, sample buffers or
changes to grant, repair or scheduling decisions. The hooks compile out
in Release. The older Mac build can still supply the matching sender data.

**Two starting points.** A validated audio fragment after a gap strictly
over 100 ms opens a `gap` window even if its grant has expired. The
fragment timestamp is taken just before decoding the header. A probe
interrupts that window. An accepted probe echo opens an `echo` window
which owns the following return until fresh output. A further long gap
in this window counts as `gapDuringEchoReturn` without opening a second
window. Probe waiting belongs to the existing `probing` measurement.

**One ending point.** The first handoff with any grant-valid original
audio ends a window. A partial or already buffered packet can qualify.
An empty slot, expired output, late arrival or repair submission cannot.
The first completed assembly can itself be late. A later handoff can
come from a different packet. These are successive milestones on one
clock, with no assertion that the same samples crossed each boundary.

| Suffix on gap or echo timing | Measurement |
| --- | --- |
| `ReturnToSource` | Window start to first fresh handoff, all successful windows |
| `UntilEligible` | Start to first fragment passing the grant check |
| `EligibleToAssembly` | That fragment to first complete grant-valid assembly |
| `AssemblyToSource` | First assembly to first fresh handoff |

The last three rows record only on completion with an assembly. They
share a denominator. `SourceBeforeAssembly` counts the other successes.
For probes, `echoToRenewal` times the first subsequent ordinary grant
issue, `echoToFragment` the first validated header and `renewalToEligible`
the first usable fragment after renewal. The fragment need not use that
first grant. Each of these three records at its own milestone, so check
sample counts before comparing.

Use `--media-timing` on the [paired exports](transport-timing.md#4-repeat-the-physical-measurement).
A missing count on this instrumented build means zero occurrences. A
missing timing has no samples. Older builds lack these fields altogether.

- `FirstIneligible` counts windows whose first returning grant failed.
  `LateAssemblies` counts late packets before the window ends.
- `EmptyBeforeAssembly` and `EmptyAfterAssembly` count empty scheduled
  slots up to the first fresh handoff or interruption. They precede
  late repair and exclude the period before the first returning fragment
  for ordinary gaps. No scheduled slots exist while probing.
- A second gap, probe, pause or stop ends an unresolved ordinary window
  as `gapReturnSuperseded`, `gapReturnProbed` or `gapReturnReset`.
  The corresponding echo outcomes are `echoReturnReprobed` and
  `echoReturnReset`. A live snapshot may still have one open window.
  Aggregate counts continue past the incident and trace limits.

Verification passed 25 focused Debug tests and 34 Release tests. The
[fixtures](../../RelayCore/Tests/RelayCoreTests/RelayReturnWindowTests.swift)
cover the strict gap boundary, partial and late packets, repeated
gaps, reset, probe overlap and the incident cap. The encrypted loopback
stall test checks renewal and fresh handoff in Debug and the absence of
new timing fields in Release. The signed iPhone build passed verification.

## 3. Reproduce the comparison

```sh
swift run --package-path RelayCore relay-metrics-compare --freshness phone.json mac.ndjson
```

A Mac JSON report also works. The command reuses the stream ID and
chunk checks in [MediaTimingComparison](../../RelayCore/Sources/RelayMetricsCompare/MediaTimingComparison.swift).
It requires receiver grants. It uses the stream counters rather than
the session-wide totals, which can span multiple shares.

1. Read the sender rejection total and the pause subset first.
   The reason counts include that subset. Earlier Mac reports do not
   record the cause of every paused rejection separately.
2. Check that all probes reached a fresh handoff before reading the
   phase totals. The tool withholds this split when an episode is
   incomplete, counts differ, or the totals cannot be reconciled.
3. Check how many ordinary returns ended in source audio, another gap,
   a probe or a reset. The 20 ms row is an inclusive histogram edge
   covering two packet periods. It is a descriptive cutoff.
4. Use only completed windows containing an assembly for the three
   phase means. Use `--media-timing` for detailed timings and counts,
   including first renewal and ineligible fragments after an echo.

Older reports can show probe times but cannot recover the missing
ordinary return observations. The [comparison tests](../../RelayCore/Tests/RelayMetricsCompareTests/FreshnessSummaryTests.swift)
cover incomplete recovery, invalid subsets, the exact 20 ms edge and
a fresh handoff before any new assembly.
