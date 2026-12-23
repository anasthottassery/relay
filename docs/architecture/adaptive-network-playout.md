# Adaptive network playout for bursty delivery

Date: 2026-12-08. Scope: live Mac-to-iPhone DTLS audio on
`scratch/relay-v1-roadmap`. The first successful iOS-to-macOS audio transmission
remains an achieved milestone.

## Subsequent V2 behavior

The negotiated live path adds [freshness checks](media-freshness.md),
[backlog recovery](../testing/media-recovery.md) and
[gradual delay recovery](reclaim-playout-delay.md). The original policy
below still applies to V1. Its advice to retain a grown target for the
whole stream has been superseded for V2.

## Problem and evidence

The [paired timing investigation](../testing/media-delivery-scheduling.md) recorded
2.4 GHz iPhone delivery gaps up to 257 ms and relative delay variation up to
263 ms, despite regular Mac submission. Relay's fixed 80 ms network deadline
converted intact but late packets into silence. Increasing the render ring alone
cannot repair PCM that the upstream deadline policy has already replaced.

This is local-network delivery timing, not the internet subscription bandwidth.
The trace does not isolate one radio, driver or access point as the cause.
The new policy responds to packet timing; it does not guess the Wi-Fi band.

## Decision

| Decision | Status |
| --- | --- |
| Bounded memory/work, monotonic output sequences, no replay of played audio | LOCKED |
| Grow a local deadline allowance when forward-progress audio arrives too late | PROVISIONAL |
| Start at 80 ms, grow to at most 300 ms, add 20 ms safety margin | EXPERIMENTAL; listening and lip-sync acceptance required |
| Retain the grown allowance during this sharing interval; reset on pause/resume or new stream | PROVISIONAL |
| Capacity 64 packets; partial-fragment lifetime 340 ms | EXPERIMENTAL bounds matched to the deadline budget |
| Codec, FEC, transport replacement and RF/access-point optimization | OPEN; outside this change |

`RelayLiveMediaBuffering` centralizes production settings. Standalone
`RelayDeadlinePlayout` remains fixed unless a larger `maximumTargetPackets` is
provided. The live factory enables adaptation and existing clock correction.
The render ring, audio format, sender, DTLS envelope and control protocol do not
change.

The live path now also [preserves unexpired partial PCM](partial-pcm-playout.md)
when a complete packet is missing at its deadline. Older test results below
describe the original adaptive policy before that change.

## Algorithm and ownership

```mermaid
flowchart LR
    A[Authenticated DTLS fragments] --> B[Bounded reassembly]
    B --> C[Sequence and deadline admission]
    C --> D[Adaptive network timeline]
    D --> E[Existing PCM render ring]
    E --> F[iPhone audio hardware]
    C --> G[Late forward-progress packet]
    G --> H[Grow future deadline within limit]
    H --> D
```

The receiver worker supplies local monotonic time. For an arriving sequence
behind the next expected sequence, reconstruct its approximate deadline from the
current timeline and 10 ms packet spacing. If it is genuinely late, add the
rounded lateness plus two packets of margin, clamped to the remaining target
budget. Shift future deadlines by that amount and reset the drift controller.
Do not rewind `expected`, replay PCM or dump a catch-up burst.

The next packet is compared against the **shifted** deadline. Therefore one
late burst does not cause a fresh delay increase for every packet it contains.
Only new forward-progress arrivals can teach the policy. Duplicates, already
played audio, ordinary reordering and missing packets by themselves do not grow
it. The media envelope has no sender capture timestamp, so short producer stalls
can resemble delivery jitter; the policy cannot identify their cause. After sustained starvation the existing capture-pause recovery policy takes
over, still requiring observed progress over time. Raising storage capacity does
not extend its existing 320 ms starvation threshold.

Reassembly uses a separate lifetime: 340 ms from the first fragment, with at most
64 incomplete packets. Otherwise its old 120 ms expiration could discard a split
packet before the larger deadline budget could help. Expiration, payload length,
stream identity, packet capacity and late admission checks still apply.

## Limits and tradeoffs

Growth pauses network output while future deadlines move. The renderer can drain
and re-prime once; audio already concealed cannot be recovered. Expect a possible
break during the first bad burst, not a claim of seamless adaptation. Subsequent
bursts inside the allowance can play continuously. Loss or outages beyond the
budget still conceal audio and remain visible in the existing counters.

The target is an allowance on the receiver timeline, **not an end-to-end latency
measurement or hard 300 ms total limit**. Capture, delivery, the render ring,
hardware and existing slow clock correction also contribute. Occupancy feedback
can add further delay under persistent burst patterns. Storage remains bounded;
latency/lip-sync needs physical measurement. More buffering may be appropriate
for music yet noticeable with a movie.

Do not shrink the target during active sharing in this first version: repeated
shrink/grow cycles would repeatedly drop or rebuffer audio. There is no persisted
network preference and no silent-audio/background workaround.

## Verification

Deterministic tests compare the old fixed allowance with identical 200 ms and
260 ms delivery batches, including wraparound and exact payload validation.
Additional cases cover a stable 20 ms delivery pattern, real packet loss,
duplicates, stale packets, worker stalls, capture pauses, fragment expiration,
bounded outages, and the coupled render ring. These are modeled delivery patterns
at the scale observed in traces, not replay of an unavailable raw packet capture
and not proof that every 2.4 GHz network will work.

Study the sequence/deadline calculation first, then the paired fixed/adaptive
test, then the production factory and receiver metrics. Keep a network-buffer
failure distinct from a renderer underrun or sustained clock mismatch.

Validation on 2026-12-08: all 13 new adaptive tests passed. The complete package
suite passed (136 Core XCTest, 12 Security XCTest and nine Swift Testing tests).
In each 20-second 200/260 ms batch scenario, the fixed policy concealed more than
500 packets after the first second; the adaptive policy concealed none after that
warmup and grew once. Five-minute simulations with ±1000 ppm source clocks also
had no post-warmup concealment and stayed below the 64-packet capacity. Their
maximum synthetic source-to-deadline ages were approximately 395 and 417 ms,
illustrating why the target is not a hard latency cap. The live receiver now uses
this factory at startup and resume. Initial physical listening reports noticeably
fewer breaks, but residual breakup remains unresolved; see the
[device results and checklist](../testing/adaptive-network-playout.md).
