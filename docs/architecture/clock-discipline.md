# Continuous clock discipline — audit item 4

## Why a fixed buffer was insufficient

Mac capture, iPhone monotonic time and iPhone audio hardware are separate clocks.
Nominal 48 kHz does not mean identical physical sample rates. A sustained 1000 ppm
mismatch accumulates 48 samples per second. A finite buffer eventually empties or
fills even if every packet arrives. More capacity postpones that failure.

The original iPhone-to-Mac audio transmission remains an achieved milestone.
This change applies to the live Mac-to-iPhone datagram path, not the legacy TCP
microphone/fixture path. It does not fix the separate 2.4 GHz delivery problem.

## Two bounded feedback loops

1. `RelayDeadlinePlayout` slowly adjusts its nominal 10 ms deadline spacing from
   the sequence horizon of buffered audio. The horizon tolerates a missing interior
   packet; a missing current packet still produces the existing concealment.
   This keeps the source clock from walking out of the receiver's reorder window.
2. `RelayPCMRenderRing` adjusts source samples consumed per hardware output frame
   using ring occupancy. A precomputed 32-tap, 256-phase Blackman-windowed sinc
   interpolator handles fractional consumption. Stereo channels share one phase.
   The engine still requests and receives its normal output frame count.

Both use `RelayClockDiscipline`: a two-second low-pass occupancy error, proportional
gain of 1000 ppm per packet, ±2000 ppm cap and a 250 ppm/second slew limit. Positive
correction consumes faster. These are controller outputs, **not measurements of
physical oscillator error**, and not network-latency estimates. Proportional
feedback permits a small steady occupancy offset instead of an accumulating
integral during outages. At 1000 ppm, the steady offset is approximately one
packet; it is not a requirement to hit the target exactly.

| Decision | Classification |
| --- | --- |
| Bounded work/storage and no locks, allocation, logging or dispatch in render | LOCKED |
| Correct both timing boundaries, preserve one phase for stereo | LOCKED |
| Occupancy feedback, controller constants and resampler quality settings | EXPERIMENTAL pending device listening, CPU/power and spectral validation |
| Keep concealment, deadline skips and fresh-stream recovery for large outages | LOCKED behavior; drift control must not mask outages |
| Product latency/lip-sync and supported maximum physical drift | OPEN |

The sinc table is allocated at ring construction, outside rendering. Rendering
performs bounded multiply/add operations and atomics. Its 0.96 normalized cutoff
provides a small anti-alias margin; 32 taps are a quality/cost tradeoff, not a
claim of mastering-grade or mathematically perfect band limitation. The kernel
looks ahead 31 source samples and is centered about 15 samples ahead of the read
cursor. Startup omits approximately that initial fraction of a millisecond; this
path is intentionally resampled and is not bit-exact PCM transport.

The live ring reserves 32 lookahead frames in its target and permits 24 packets
total instead of 12. This gives correction headroom around large hardware quanta
(for example 4096 frames) without forcing a 240 ms startup target. Capacity must
also accommodate audio arriving between the last unprimed render callback and
the next callback: target plus a complete hardware quantum plus a packet. The
coupled simulation exposed startup overflows with a 16-packet cap. The target still
depends on the observed quantum: base four packets plus lookahead, or the rounded
quantum plus three packets and lookahead, whichever is greater. The third packet
provides margin for correction offset plus packet/timer quantization. Capacity is 11520
frames at 48 kHz; target and capacity are different. Extremely large callbacks
outside that budget still cause bounded underflow/rebuffering, not allocation.

Clock state resets when the deadline timeline reanchors, its worker skips a large
stall, four consecutive packets are concealed, the render target grows, or the
ring underruns. Pause/resume creates fresh playout/ring state. Ordinary arrivals
must never reset the controller. The old exact-copy mode remains the default for
standalone ring/policy callers; the live receiver/player explicitly enable drift
correction, including the receiver's resume path.

## Evidence and remaining acceptance

`RelayClockDriftTests` covers controller bounds/slew, invalid observations,
20-minute ±1000 ppm source simulations (including sequence wrap), burst jitter,
worker stalls, five-minute hardware-clock simulations, both loops coupled with a
large hardware quantum, DC gain, tone amplitudes and stereo phase through wraps.
Long ring simulations scale the sample rate while retaining 10 ms packets and
the same packet-domain controller. Tone checks use actual 48 kHz samples.

Validation on 2026-11-19: all **122 shared tests passed** (109 Core XCTest,
nine Security XCTest, four Swift Testing tests), including six new drift tests.
The iOS device build passed. This is automated implementation evidence, not
physical-device listening acceptance.

The tests exposed two implementation mistakes before acceptance: resetting the
deadline controller on every arrival, and failing to budget interpolation lookahead.
They also rejected an excessively slow initial controller response under negative
drift. This is why feedback design needs simulated time and failure assertions,
not only a short listening test.

Reports include `deadlineClockCorrectionPPM`, `renderClockCorrectionPPM`,
`renderConsumedSourceFrames` and `renderResampler`. Rendered output frames and
consumed source frames now have deliberately different meanings. Correction fields
are last snapshots, not distributions or proof that a run was stable. Existing
concealment, late packet, overflow and underrun metrics remain necessary.

Device validation remains required: run a continuous clip for at least 20 minutes
on the same known-good network, awake and display-off; save reports; assess
audible quality, latency, temperature and power. Physical playback has not yet
validated this implementation. Audit items 1, 3 and 7 stay deferred.

Study in order: the clock mismatch calculation, deterministic controller tests,
deadline integration, then resampler and coupled simulation. The key design
distinction is short-term jitter versus sustained rate mismatch.

Apple references: [source-node realtime constraints](https://developer.apple.com/videos/play/wwdc2019/510/)
and [render callback contract](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock).
