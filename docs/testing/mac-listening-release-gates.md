# Mac-to-iPhone listening: verification and study guide

## What changed, in commit order

1. `dd7204f` — corrected the product contract. Read the distinction between
   system audio mirroring and a virtual output device before studying the code.
2. `70251fb` — playback-only iOS audio session. Follow lease ownership from
   player start through final stop. The release-path correction is in step 4.
3. `388d1af` — ScreenCaptureKit source and transport integration. Trace an audio
   callback through conversion, frameization, negotiation, and send completion.
4. `1b47bc2` — listening UI, stable SwiftUI transport ownership, interruption
   handling, background-audio declaration, and report sharing. Compare visible
   status with actual transport state; a negotiated stream is not audible proof.
5. `817e3ae` — token-based sender backpressure and regression tests. Study why
   old callbacks must not mutate a new connection's accounting.

Use `git show --stat <commit>` first, then `git show <commit>` to read one change.
Each commit includes documentation. Changes exist only on
`scratch/relay-v1-roadmap`; no other branch was checked out or created.

## Automated evidence (2026-11-11)

- Existing suite: 62 core tests, two real TLS handshake tests, four security
  tests passed. Simulator iOS and macOS builds passed.
- New sender-budget tests: two passed, covering withheld completions, overflow,
  reset, old completions, and duplicate completions.
- Signed macOS and physical iPhone builds passed.
- Scratch app installation and process launch succeeded on the paired iPhone 13.
- Desktop visual inspection failed in the computer-control tool's capture
  service; this is not a Relay capture result.

## Physical-device acceptance still required

Record a result and export both endpoint reports for each run. Do not mark
these complete from build results or from the test fixture alone.

| Scenario | Required observation | Current evidence |
| --- | --- | --- |
| First pairing and reconnect | Correct Mac selected; wrong secret rejected; saved pairing reused | Manual pending |
| Capture consent | Clear denial/recovery; stop while prompt is open; retry works | Manual pending |
| Music, browser video, movie | Mac source audible on iPhone; correct L/R channels | Manual pending |
| Wireless-headphone routing | iPhone plays; Mac silent during sharing; Mac sound returns on Stop | User confirmed 2026-11-11; sustained playback still fails |
| Quiet source and pause/resume | Resume without stuck session or unexpected burst | Manual pending |
| 30-minute stream | No persistent breakup or increasing lag; inspect metrics | Manual pending |
| Wi-Fi interruption | Visible failure, bounded work, successful reconnect | Manual pending |
| Screen lock / phone call | Background listening; controlled interruption and reconnect | Manual pending |
| Headphones removed | Disconnect instead of unexpected speaker playback | Manual pending |
| Accessibility | Large text, VoiceOver labels, usable controls on small screen | Manual pending |
| Movie lip-sync | Measure audio/video offset and decide acceptable product target | Manual pending |

See [listening timing investigation](listening-timing-investigation.md) for the
same-router run with 155 underruns and the next diagnostic experiment. The routing
confirmation does not certify every media source, stereo order or failure path.

## Release blockers and limitations

This is a development candidate. Continuous clock-drift compensation, automatic
reconnection, polished QR pairing, full route-change recovery, and a macOS virtual
audio output device are not implemented by these commits. The audio tap now uses
`mutedWhenTapped` to suppress captured applications' local output during sharing.
Verify Mac silence during playback and restoration after Stop, disconnect, capture
failure and app termination. DRM-protected content capture is not guaranteed.
Local send completion is not remote playout acknowledgement.

Device evidence now includes arrival gaps, playback underruns/overflows, a fixed
capture-buffer metadata defect, and the sender hitting its local submission cap.
Do not label smooth listening fixed based on builds or bounded sends alone.
If it persists, correlate underruns/overflows, captured format, arrival intervals,
CPU load, and duration, then isolate capture, transport, and playback with fixtures.
Changing buffer sizes without that evidence can hide a fault by adding delay.
