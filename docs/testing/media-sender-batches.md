# Sender capture-batch regression — audit item 2

Date: 2026-11-19. Branch: `scratch/relay-v1-roadmap`.
Implementation ID: `media-batch-queue-20261119`.

## Problem reproduced before changing the sender

Capture/conversion can hand the sender multiple 10 ms PCM packets at once.
The previous DTLS sender iterated the entire batch on its socket queue, admitting
only 16 outstanding datagrams. Each stereo packet needs four datagrams, so the
first four packets filled that budget. Completion callbacks on the same serial
queue could not run until the batch loop finished. Every remaining packet was
discarded, even when the network could deliver it immediately. A separate
one-handoff semaphore could also discard a subsequent batch before submission.

The new localhost integration regression sends eight distinct 3,840-byte packets
in one call. Before the fix, packets 4–7 became receiver silence, and the sender
reported four dropped packets. This reproduced application loss without Wi-Fi.
After the fix, all eight sequence numbers and payloads arrive intact, with zero
sender drops. This does not attribute all historical breakup to this bug.

## Admission and submission are different responsibilities

`RelayMediaSendQueue` in RelayCore is a deterministic policy with an injected
monotonic time. It owns no sockets or platform callbacks. `RelayDatagramSender`
in RelaySecurity serializes that policy with a short admission lock and performs
network operations on its existing socket queue.

| Rule | Current value / behavior | Decision |
| --- | --- | --- |
| Total pending plus submitted packets | 12, at most 46,080 PCM payload bytes; encoded datagrams and framework storage are additional | PROVISIONAL size; LOCKED boundedness |
| Submitted packets | At most four; at most 16 datagrams with the current envelope | PROVISIONAL |
| Pending packet age | Expire at 80 ms residence, checked on admission and before submission | PROVISIONAL value; LOCKED stale-work rejection |
| Capacity overload | Evict oldest pending packet to admit fresh audio; if all capacity is submitted, reject incoming work | PROVISIONAL policy |
| Invalid input | Reject control, empty and oversized packets before they can evict valid work | LOCKED |
| Send completion | Release a packet reservation after all its fragments complete, then drain pending work | LOCKED accounting invariant |
| Stop | Close admission, clear pending work and reservations, cancel the association | LOCKED |

A batch that fits available capacity no longer loses packets just because the
four-packet submission window fills. Completion of submitted work makes room for
the next pending packet. The reservation counts attempted sends until every
fragment's callback finishes, including failed sends. A completion is local
transport progress, not proof that the iPhone received or played the packet.

The sender schedules at most one additional ingress drain while a drain is
running; queued closures do not retain arbitrary caller batches. The admission
lock never waits for network completion. This is not a lock-free audio callback
API: callers still use Relay's existing capture/conversion worker handoff.

At the current format, twelve packets represent 120 ms of PCM, but that is a
capacity description, not an intentional startup delay. Fresh packets submit
immediately when a slot is available. Age is measured from sender admission,
not capture time. Already submitted network work cannot be recalled, and pending
expired work can remain stored within the capacity bound until the next drain,
admission or stop. No 80 ms end-to-end guarantee is claimed.

`senderDroppedPackets` counts invalid, expired and capacity-evicted packets.
The existing aggregate does not distinguish these causes. Successful completion
and send failure retain their existing metrics. Inputs before readiness or after
stop are ignored as before; normal teardown does not count as network overload.

The legacy TCP `RelayAudioSendQueue` remains separate: it has different overload
semantics and does not implement this media-age policy.

## Verification and learning exercise

Run `swift test --package-path RelayCore` from the repository root.

- Integration: one eight-packet stereo batch over real authenticated localhost
  DTLS, exact received payloads, sequences and zero sender drops. This test failed
  against the old sender and passes with the new implementation.
- Pure policy: a full twelve-packet burst drains in order within the four-packet
  limit; stalled sends retain a bounded count and evict only unsent work; fully
  submitted capacity rejects new work; expiry is checked exactly at its boundary;
  reset and duplicate completions cannot release new reservations; invalid input
  cannot evict valid pending audio.
- Full shared suite: **116 tests passed**, zero failures (103 Core XCTest,
  nine Security XCTest, four Swift Testing security tests).
- Signed `RelayMac` (arm64 macOS) and `RelayIOS` (generic iOS device) builds
  passed. Mac deep/strict signature verification passed; the embedded playback
  helper retained exactly the sandbox and sandbox-inheritance entitlements.

Study the regression first, then the pure queue, then the sender integration.
Trace packets 0–7 with the first four completions withheld. The key lesson is to
separate accepting a bounded burst from submitting work to a bounded transport.
Simply raising the submission limit would move the failure to a larger batch.

## Scope and acceptance limits

This change fixes audit item 2. Items 1 (2.4 GHz delivery), 3 (pause/session
recovery) and 7 (Mac source control) are explicitly deferred. Clock drift, UI-thread
handoffs and other audit findings remain separate increments. The original
iPhone-to-Mac audio proof of concept remains achieved.

Physical-device listening has not yet validated this revision. Use the same clip,
format and network band for a comparison, save both reports with this build ID,
and compare sender drops, concealment and audible gaps. Keep source-control and
repeated pause experiments separate. Passing localhost tests establishes batch
integrity, not release readiness or a fix for the wireless delivery problem.
