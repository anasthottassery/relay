# Listening timing investigation

## Verified observations, 2026-11-11

The user tested Mac build `ada5d80` with the installed iPhone build on the same
Wi-Fi router. They confirmed all three routing behaviors: audio reaches the
iPhone, captured Mac output is silent during sharing, and local sound returns
after stopping. A run lasted over 30 seconds but broke up heavily and eventually
stopped with the local send queue full. This is a routing milestone, not a stable
playback or production-readiness result.

The iPhone report with run ID `3E714C08-DD92-4D5E-9473-B7452D6A83F1`, started at
2026-11-11T13:51:27Z, covers a 137.24-second connection session with multiple
sharing attempts. Do not treat that duration as continuous audio duration.

| Measurement | Observed value |
| --- | ---: |
| Received audio packets | 8,723 |
| Audio payload bytes | 33,496,320 |
| Decode / scheduling failures | 0 / 0 |
| Missing audio sequences | 0 |
| Playback underruns | 155 |
| Dropped playback chunks | 2,275 |
| Dropped playback frames | 1,092,000 |
| Maximum inter-packet arrival gap | 418.64 ms |
| Playback maximum occupancy/target | 5,760 frames = 120 ms |
| Maximum control RTT | 509.11 ms |

Mac logs show send queue exhaustion with 20 pending packets and four submitted
operations. Maximum local completion durations across three failed sessions were
214.71 ms, 197.67 ms and 68.48 ms. These callbacks include local queue scheduling;
they are not measurements of network transit time. No capture batch larger than
12 packets was logged in the inspected interval.

## Interpretation and next experiment

Continuous application sequence numbers and zero decode failures point away from
invalid protocol data. The playback queue demonstrably discards valid audio when
bursts exceed its bound. Receive gaps exceed the playback buffer's entire budget.
We have not yet separated source cadence, conversion delay, MainActor scheduling,
transport delivery, and receiver processing. Being on one router does not settle
which of these caused the gaps.

Keep queue sizes and wire format fixed while instrumenting those boundaries.
Use monotonic durations within each endpoint; do not subtract timestamps from
different devices. Compare capture callback gaps, capture-to-conversion delay,
conversion time, handoff delay, local send completions and receive processing.
Only then choose whether to change queue ownership, pacing, transport, or the
latency policy. A larger buffer might reduce starvation while worsening movie
lip-sync; it is not a substitute for finding the delay.

The original iPhone-to-Mac proof of concept remains achieved. The current product
direction is Mac audio on iPhone with wireless-headphone routing.
