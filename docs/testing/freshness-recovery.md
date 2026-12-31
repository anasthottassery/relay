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
