# Media grants and the origin of an audio packet

## Why sequence numbers are insufficient

In the [paced delivery test](../testing/5ghz-playout-age.md), a full FIFO keeps
advancing every 10 ms even when the dialogue is five seconds behind the picture.
A small queue on the phone tells us nothing about earlier queues. Mac and iPhone
uptime readings also have unrelated origins.

## Contract

A grant is a numbered message the iPhone sends over the stream's authenticated
DTLS connection. The Mac may attach that number only to PCM from capture callbacks
at or after receipt. The iPhone can measure elapsed time since it issued the
number on its own clock. This bounds age from the contributing callback through
the point being checked, including the return trip and waiting for capture.
It excludes any delay before the callback, internal sample converter history,
the final render buffer, hardware and the display. Exact lip-sync still needs
an external picture and sound measurement.

```mermaid
sequenceDiagram
    participant P as iPhone
    participant M as Mac
    P->>M: grant 42, phone stores local issue time
    M->>M: receive grant, then capture PCM
    M->>P: fragments tagged 42
    P->>P: check local elapsed time on arrival and at output
```

* Control v7 adds optional `supportsMediaGrants` on hello and `usesMediaGrants`
  on the offer. Absent fields preserve the original V1 DTLS format. Both
  endpoints must agree to V2. The ordinary packet codec is unchanged.
* RLYG contains four magic bytes, version 1, mode (0 grants PCM, 1 requests
  a probe echo), two zero bytes, stream UUID and a nonzero big-endian UInt64.
  A number is scoped to a stream. The existing DTLS association authenticates it.
* RLYD V2 adds the same eight-byte number after the 32-byte header. Four
  960-byte fragments still carry one 48 kHz stereo Float32 packet. All fragments
  of a packet must agree. Partial PCM retains the number too.
* The tap already stamps each slot. Copy that stamp before returning the slot
  to the producer. Carry the oldest contributing input block across frameizer
  boundaries. The sender-local uptime stays off the wire.

This first step defines the format and capture provenance. Neither app requests
the new mode yet. Run `swift test --package-path RelayCore --filter RelayMediaGrantTests`
to study mixed fragment IDs, malformed messages, legacy defaults and split input.
