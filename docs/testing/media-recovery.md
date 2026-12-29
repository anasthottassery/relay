# Backlog recovery and lip-sync

**Decision** — During active V2 playback, let a congested path drain before
admitting another capture interval. [Freshness checks](../architecture/media-freshness.md)
alone can reject endless stale data. At equal arrival and service rates the
old queue never shrinks. A reverse message lets the source stop adding to it.

```mermaid
stateDiagram-v2
    [*] --> Listening
    Listening --> Probing: prolonged stale data or capture stall
    Probing --> Probing: expired echo or old PCM
    Probing --> Listening: timely echo then new capture grant
    Listening --> Paused: user pause or interruption
    Probing --> Paused: user pause or interruption
    Paused --> Listening: explicit resume
```

* Trigger once after 450 ms without a complete packet after playback begins,
  120 ms since a rejected fragment without a new complete packet, or three
  expired real outputs in a row. A capture pause and a network stall can
  look identical. No idle watchdog runs before the first evidence of media.
* Invalidate all old numbers. Clear reassembly and deadline state. The player
  publishes the write position for the render consumer to discard through.
  Only that consumer moves its read position. It resets resampling and primes
  again while preserving new samples written after the boundary. A callback
  already running and audio already handed to the OS cannot be recalled.
* Every 50 ms request a short echo instead of granting capture. On the Mac
  receiving a newer probe invalidates earlier grants. The tap keeps the Mac
  muted but PCM cannot be submitted. One outstanding echo is allowed. Queued
  network data can drain. Reordered messages cannot restore old grants.
* Accept a matching echo within 100 ms, relaxing to 200 ms after one second
  for a slower path. Video sync can also exit after 250 ms with
  [two independently arriving moderate replies](video-sync-dropouts.md#6-shorten-the-wait-for-fresh-capture-after-a-hard-reset).
  Only a later ordinary grant authorizes new PCM. If the
  path cannot return an echo in time, playback remains silent. Old data can
  never restart a stopped or paused stream. A pause clears outstanding probes.
* Compare `backlogRecoveries`, `backlogProbesSent` and `backlogProbeReplies`
  with sender suppression, grant ages and render silence. A successful echo
  establishes responsiveness only. Check for actual PCM afterward.

## Reproduce the delay comparison

```sh
swift test --package-path RelayCore --filter 'RelayPlayoutAgeTests|RelayMediaFreshnessTests|RelayPCMRenderRingTests|RelayDatagramMediaTests'
```

The [original fixture](5ghz-playout-age.md) generates a packet every 10 ms for
30 seconds. The forward FIFO serves one every 15 ms from seconds 3 to 18 and
one every 10 ms otherwise. Recovery uses the same service schedule, an instant
reverse path and one forward service slot per probe reply. The virtual clock
measures production to deadline output, excluding hardware and render latency.

| Scenario | Peak PCM age | Final PCM age | Complete PCM outputs |
| --- | ---: | ---: | ---: |
| Healthy V1 | 80 ms | 80 ms | 2,993 |
| Healthy V2 | 80 ms | 80 ms | 2,993 |
| Paced FIFO V1 | 5,300 ms | 5,300 ms | 2,178 |
| Paced FIFO V2 | 330 ms | 90 ms | 1,835 |

In this run, V2 recovered seven times. The longest gap between real outputs
was **1,460 ms**. All 1,001 slots in the last ten seconds including both
endpoints delivered current PCM. During overload V2 delivered fewer packets.
The result demonstrates the cost of choosing freshness. It does not establish
smooth playback during persistent congestion. The live DTLS loopback also
tests a stopped capture sequence, real probe echo and resumed PCM without a
new connection. The fixture does not model a particular router or Wi-Fi band.

## Device acceptance still required

Use the [two-minute flash and tone fixture](lip-sync-fixture.md) for comparable local playback.

1. Use matching builds, start a fresh connection and verify `mediaFreshness`
   says `v2 receiver grants`. Play a local video with simultaneous flashes
   and clicks through the Mac tap to the iPhone speaker.
2. Record screen and speaker together using an independent camera. Compare
   flashes to clicks at start, after two minutes, and following a slowdown.
   Record the camera frame rate and the same clip through the Mac speakers
   as a reference. Repeat with the same positions on both bands.
3. Include screen-off playback. Check user pause, interruption, explicit
   resume and Stop Sharing. Save the report with each run. Compare audible
   gaps, time to fresh audio, sustained offset and offset growth separately.
   A small buffer or good round trip alone cannot certify lip-sync.
