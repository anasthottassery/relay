# Checking the freshness of live Mac audio

**Decision** — Enable [media grants](media-grants.md) for a V2 offer after a
capable iPhone hello. Both apps need this update. Otherwise Relay still uses
V1 and reports `mediaFreshness = v1 unmeasured`. A negotiated V2 stream rejects
untagged fragments. No change to discovery, pairing, the audio tap or test files.

## Follow one packet

1. During active listening, the phone issues a number roughly every 50 ms on
   its existing 5 ms tick. At most one send awaits completion. Keep 12 recent
   issue times. Pausing clears the list without reusing any numbers.
2. The Mac keeps the eight newest increasing numbers and their local receipt
   times. At submission it selects the newest one preceding the packet's
   oldest contributing callback. A packet cannot wait on the Mac for 80 ms
   or use a grant received 300 ms ago. Missing timestamps fail closed and
   release the submission slot. The sender coalesces no future audio.
3. The phone checks each fragment **before reassembly**. Before handing real
   PCM to the player, including partially salvaged samples, it checks again.
   A packet aged 330 ms on arrival can expire during 80 ms of buffering.
   Silence synthesized locally has no sender age.
4. Elapsed grant age above **400 ms** is discarded. This is an experimental
   safety ceiling, never a delay target. It allows the old 300 ms jitter
   budget plus 100 ms for grant cadence, transit and processing. No extra
   wait for a grant round trip on each packet. A slow reverse path can
   reject otherwise usable audio. Measure the cost before tuning the limit.

## What to read in the report

| Field | Interpretation |
| --- | --- |
| `mediaFreshness`, `mediaGrantLimitMilliseconds` | Negotiated mode and safety ceiling |
| `grantAgeAtAssembly` | Timing distribution for complete accepted packets |
| `grantAgeAtPlayout` | Timing distribution for PCM passing the final check, including partial audio |
| `mediaGrantsReceived`, `mediaGrantSendFailures` | Mac accepted grant count and phone send failures |
| `senderWithoutFreshGrant` | Subset of `senderDroppedPackets` failing the sender check |
| `staleMediaFragments`, `staleMediaOutputs` | Separate units for rejected fragments and rejected playout deadlines, including invalidated numbers |

Age includes the reverse path and sampling interval. Never equate these
histograms to measured picture-to-sound offset. Count rejected data and
renderer silence alongside delivered audio. An empty histogram cannot prove
success. This gate alone cannot drain an upstream FIFO that keeps receiving
new audio at its service rate.

Run `swift test --package-path RelayCore --filter 'RelayMediaFreshnessTests|RelayDatagramMediaTests'`.
The loopback test waits for a real DTLS grant, rejects six stale packets on
a four-slot sender and verifies the next current packet arrives byte for byte.
