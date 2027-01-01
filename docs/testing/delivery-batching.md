# Delivery batching and repair admission

## 1. Isolate the wait before a burst

Start with the same paired Debug exports used for the
[packet journeys](missed-packets.md). Use ordinary two-part compact
stereo and Video sync. Keep the reports local.

```sh
swift run --package-path RelayCore relay-metrics-compare --delivery-batches phone.json mac.ndjson
swift run --package-path RelayCore relay-metrics-compare --replay-scheduling phone.json mac.ndjson
```

The new report reuses the consecutive matches from `PacketSpacing`. It
compares local intervals on each endpoint. A gap qualifies when two
adjacent iPhone callbacks are over 100 ms apart and the same fragments
were submitted at most 20 ms apart on the Mac. This includes gaps
between halves of one audio packet. A reset, duplicate, reordered
fragment or missing match cuts the run.

For each qualifying gap, start a fixed 20 ms window at the first
returning callback. The window corresponds to the largest render request
in the [previous headphone run](missed-packets.md#6-channel-1-field-results).
Count a compressed window only if the same returning fragments span
over 20 ms of Mac submissions and include at least two final fragments.
The first observation is included. This test excludes the preceding
silence from both spans. It describes scheduling at application boundaries.
It cannot tell which network hop or operating system queued the data.

The number of final fragments estimates how many packets could complete
within the window. When a stopped phone report includes missed sequences,
the overlap line counts only confirmed late assemblies with a uniquely
matched final fragment. This gives a denominator independent of the longer
packet history. Callbacks in one 20 ms window may cross a render boundary.
No inference about queue saturation follows from the window alone.

## 2. Results from five saved experiments

| Debug trace | Qualified gaps | Compressed windows | With ≥6 final fragments |
| --- | ---: | ---: | ---: |
| Channel 1 baseline | 42 | 41 | 38 |
| Channel 11 | 47 | 47 | 47 |
| Restored channel 1 | 53 | 52 | 50 |
| Channel 1 freshness study | 65 | 64 | 63 |
| Channel 1 packet study | 41 | 41 | 41 |

All five timing traces reached their event cap. Compare only the matched
prefix. In the packet study, 139 of 264 observed late assemblies had a
matched final fragment. Of those 139, **125 fell inside compressed
windows**. For the return at sequence 958, callbacks covered 18 final
fragments in 19.329 ms. The corresponding submissions spanned 159.794 ms.
The earlier [six-packet example](missed-packets.md#inspect-one-burst)
examines the subset that missed its handoff.

Three independent checks narrow the investigation.

* Across the whole stream the Mac submitted no consecutive packets over
  100 ms apart. Its slowest observed local send completion took 6.13 ms.
  There is no remote delivery confirmation in that measurement.
* The iPhone saw 89 active fragment gaps over 100 ms. The longest interval
  without a receiver tick during those gaps was 8.21 ms. Between callbacks
  the phone requested the next receive within 4.34 ms at worst. The longest
  wait from request to callback was 281.59 ms. The media queue kept running
  during the long waits. The reports lack IP receive timestamps.
* Replaying ten contiguous windows (2,682 packets) over five tick phases
  yielded zero whole misses at Mac spacing and 79–85 at phone spacing.
  Moving the first 5 ms of each burst to the first returning callback
  made at most one additional packet available by its original tick in
  each replay. This model assumes fresh grants and excludes hardware.

Keep the socket strategy and playback deadlines fixed. Making the receive
loop faster after delivery has little leverage in this replay. The data
does support checking whether an old repair attempt can prevent a newer
one from being considered when several return together.

## 3. Separate repair refusal from a missed copy

Previously, a refusal could mean either no free candidate storage or
a position already behind the reader. Debug reports now include an
optional `admission` field in each render row. The packet journey command
appends it as the last column. Older reports show a dash. The field records
the writer's actual decision, without estimating eligibility from timestamps.

* `primary` means the offer entered the ordinary queue.
* `tooLate` means the read cursor had already consumed or protected too
  much of the slot at the producer check.
* `full` means there was no free candidate slot.
* `invalid`, `noSlot` and `grantMismatch` distinguish invalid PCM, no
  matching hole and a different grant on a partial packet.

The writer's existing expiry check runs first. The render thread still
checks the actual read cursor and interpolation lookahead independently.
A queued offer with no copy is distinct from a refused offer.
