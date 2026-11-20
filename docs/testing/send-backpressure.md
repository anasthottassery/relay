# Sender overload and stale completions

## Scope: diagnostic TCP queue

The live Mac-to-iPhone stream now uses the
[bounded datagram sender](media-sender-batches.md). Its capture worker
[delivers directly](capture-worker-delivery.md) without a MainActor handoff.
The TCP queue below remains relevant to the diagnostic source path; the capture
handoff paragraph records the earlier implementation.

## Completion-driven TCP queue

On 2026-11-11 the user heard iPhone audio briefly, then the Mac showed “The network
cannot keep up.” This text came from a local 12-send reservation limit, not from
a measured Wi-Fi failure. A captured batch can submit more packets than the
window before callbacks on the same serial queue can run. Exhausting the window
must apply backpressure; it is not by itself a reason to disconnect.

RelayAudioSendQueue now retains a FIFO with at most 24 audio packets total,
including at most four submitted operations. A full submission window leaves
remaining packets pending. Each local send completion frees its unique token and
drains waiting work. Control traffic is not placed behind the pending audio FIFO.
If the total cap is reached, Relay stops the connection explicitly to bound stale
audio, reporting a local queue overflow without blaming signal strength.

These values are **PROVISIONAL**, not measured optimal settings. Current system
audio packets contain 480 frames at 48 kHz, so 24 packets represent at most 240 ms
of audio in this queue. This is not an end-to-end latency bound: it excludes the
capture ring, TCP buffers, network, receiver and output device. The queue owns
only validated, bounded Relay audio packets; platform code owns socket calls.

Historically, the conversion worker reserved its one pending MainActor handoff before draining
the capture ring. If that handoff was busy, it left data in the bounded ring
instead of converting another batch and failing immediately. The ring can still
overflow under sustained load; this remains explicit and independently reported.

TCP `noDelay` disables Nagle coalescing for the application's audio writes. It
does not remove retransmission delays or prove the network is fast. Security and
pairing remain unchanged. Both client and server parameter builders use it; the
existing phone build remains wire-compatible with the updated Mac.

Stop discards unsent packets but retains reservations for already-submitted work
until their callbacks arrive. Disconnect resets the entire queue. Unique tokens
and connection identity guards prevent old or duplicate completions from freeing
new work. Natural file-fixture completion drains queued audio before stream-end;
explicit Stop cancels pending audio immediately.

### Evidence and repeatable checks

`swift test --package-path RelayCore` verifies a 20-packet burst drains in order,
the four-operation window, a stalled sender's total bound, stop/restart, reconnect,
and stale/duplicate callbacks. On 2026-11-11 all 70 core tests, two actual TLS
handshake tests and four security tests passed. The Mac capture tests also passed.
Both platform builds are checked before committing this change.

Mac JSON report context adds per-connection measurements:

- `audioSendQueueCapacityPackets`: total admission limit.
- `audioSendQueueHighWaterPackets`: highest pending + submitted count.
- `audioSendQueueOverflowCount`: failed audio admissions due to the total cap.
- `maximumAudioSendCompletionNanoseconds`: maximum elapsed monotonic time from
  socket submission to its completion callback, including queue scheduling delay
  and unsuccessful completions. It is neither RTT nor remote playback latency.

Values reset when a new connection is accepted; the completed run is written before
that reset. OSLog categories `Capture` and `Transport` record source failures,
large batches and queue exhaustion without recording PCM or the pairing secret.
To inspect a local failure:

```sh
/usr/bin/log show --last 5m --style compact \
  --predicate 'subsystem == "mdat.Relay"'
```

Physical acceptance remains pending: sustained iPhone playback, no Mac playback
while sharing, restoration on stop/disconnect, and measurements of arrival gaps
and underruns. A deterministic queue test cannot prove wireless listening quality.

Study: a concurrency window and a bounded waiting queue solve different problems.
The former limits work submitted to a service; the latter absorbs short scheduling
bursts. Increasing a numeric cap alone would not establish this distinction.

Reference: https://developer.apple.com/documentation/network/nwprotocoltcp/options/nodelay

## Historical immediate-rejection policy

Reproduction model: reserve the maximum number of sends, withhold completions,
and attempt another send. Relay must refuse more work. Reset the connection,
reserve again, then deliver an old completion. It must not free a new slot.

RelayAudioSendBudget implements this deterministic policy with unique tokens.
Transport owns the policy on its queue; RelayCore owns no sockets or UI. Completion
is idempotent. The tests cover overload, recovery, reconnect, and duplicate callbacks.
Only current-connection callbacks affect metrics. A send failure closes the session
and surfaces an error so the interface cannot falsely remain in sharing state.

This bounds outstanding local send operations, not TCP's internal buffers or
end-to-end latency. Sustained receiver starvation and device clock drift still
require real-device tests. No permanent network-loss inference is made from gaps.
