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

## 4. Channel 1 measurement on 1 January 2027

**Keep the current timing, format and grant limits.** The listener heard
frequent breaks with sync and quality unchanged. This was one diagnostic
run. Only the iPhone implementation label changed among the 25 configuration
fields checked against the [earlier baseline](channel-comparison.md#3-channel-1-baseline-on-1-january-2027-local-time).
The same Mac sender stayed on 2.4 GHz channel 1 at 20 MHz. Its Wi-Fi
interface carried increasing UDP bytes at signal readings from −76 to
−74 dBm. The phone reported headphones, normal receive order, Video sync,
48 kHz compact stereo, 30–100 ms targets, 1,440 prime frames and a 400 ms
grant limit. There was no independent measurement of the phone's band,
display offset or acoustic quality.

Both endpoints matched by peer session and stream. All 220 Mac chunks
were present. The receiver had one active playout interval. Its report
ended paused. The Mac withheld 64 packets, including 43 while it observed
a pause. The remaining 21 include startup and probe effects. Across the
whole run, 55 failed on grant expiry, four had no grant before capture
and five were waiting after a probe. The pause subset overlaps these
counts. Neither the subset nor the reasons imply wireless packet loss.

### Where the empty slots occurred

All 90 ordinary windows after long gaps reached fresh handoff. None
escalated to probing before that handoff. Four first fragments failed
their grant check. The phone reached a fresh handoff within 20 ms in
82 windows. The mean was 10.705 ms and the maximum was 88.627 ms.
This clock starts **after** the preceding wait for delivery.

In 11 windows source audio came from a partial or queued packet before
a new assembly. For the other 79, the mean path was 0.601 ms until an
eligible fragment, 1.076 ms to first assembly and 10.350 ms from there
to a fresh handoff. This last interval can include waiting for a future
slot and waiting for other packets. The first assembly may be too late
to play. There were 158 late assemblies within these windows.

| Pre-repair handoffs with no source samples | Slots |
| --- | ---: |
| After ordinary return, before first assembly | 8 |
| After assembly, before first source handoff | 41 |
| Outside those ordinary return windows | 270 |
| All initially empty handoffs | 319 |

The denominator is 384 concealed handoffs minus 65 partials. The 49
slots inside these windows are 15.4% of initially empty slots. They are
not all recoverable. The other 84.6% includes time with no delivery and
other unclassified periods. These counters cannot assign each of those
slots to a cause. They also exclude elapsed time while probes suspend
playout and the 5 ms timer continues running. After 47 whole repairs, 35 tail repairs and four partial
repairs, 237 of 5,573 slots were empty (4.25%) and 96 were partial (1.72%).
The renderer reported three underruns. The aggregate repair data cannot
locate those repairs inside particular windows.

### Follow one probe across both devices

The iPhone recorded 58 expired source outputs. Ten rescue attempts
reached fresh output. One separate expiry episode entered probing.
The trace provides the following sequence of observations.

1. The Mac accepted ordinary grant 578. Another 389.911 ms elapsed
   before grant 582 arrived. Grant expiry rejections began at sequence
   1,678. The Mac accepted grants 582–592 over about 1.06 ms and sent
   audio again at 1,689.
2. The iPhone's last complete sequence when probing began was 1,677.
   This identifies the preceding assembly, not which outputs expired.
   Probe 593 reached the Mac. It began withholding packets awaiting a
   new grant at 1,693. A new ordinary grant had arrived too late for
   capture 1,698.
3. The Mac submitted 1,699 using grant 595. That exact sequence and
   grant marked the first fresh handoff after the echo on the phone.
   We matched IDs without subtracting clocks. Twenty other Mac incident
   entries were omitted, so absence from the list proves nothing.

| Consecutive phases on the iPhone clock | Elapsed ms |
| --- | ---: |
| Start of probing to accepted echo | 65.823 |
| Echo to first ordinary grant issue | 4.224 |
| Grant issue to first eligible fragment | 25.241 |
| Eligible fragment to first complete assembly | 0.605 |
| Assembly to fresh handoff | 34.367 |
| Total | 130.260 |

The unrounded phase totals agree exactly. This is one observed recovery,
not an estimate of how much delay could safely be removed.

### Engineering decision

In the bounded prefix, the Mac submitted a matched fragment pair
9.394 ms apart that reached phone callbacks 326.287 ms apart. Of 65
qualifying gaps, 46 also contained compressed grant deliveries. Replaying
2,681 packets in 13 matched windows with [the existing policy](packet-spacing.md#3-replay-identical-fragments-with-two-schedules)
produced zero misses at sender spacing and 262–273 whole misses at
phone spacing across five phases. Even with grants assumed fresh,
spacing alone reproduced misses. Collapsing 5 ms of each returning burst
brought only zero to three additional packets in by their original ticks.

Keep the stale-audio protection. The next useful experiment is to join
each missed sequence to its actual submission, first and second arrivals,
grant status at deadline and final repair outcome. Distinguish a packet
never submitted, absent at deadline, present but expired, and repaired
before render. Preserve an unknown category for missing trace coverage.
On a future run this could distinguish causes of misses outside the
return windows. The saved data cannot reconstruct the 270 past misses.

All 268 Debug package tests and 34 focused Release tests passed. Debug
and Release produced identical freshness summaries for the three prior
Wi-Fi runs, the cable observation and this run. The incomplete cable
recovery correctly yielded no phase split. The render and timing digests
matched on all three scenarios with
`bash scripts/compare-playout-revisions.sh dcf4110 dfd095f`.

The [follow-up packet trace](missed-packets.md#6-channel-1-field-results)
links sender completion, callback timing, grant decisions and actual
render repairs on a new channel 1 run. The old run remains aggregate only.
