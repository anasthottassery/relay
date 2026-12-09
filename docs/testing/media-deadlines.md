# Bounded media packets and deadlines

Historical fixed-policy baseline. The live receiver now uses the
[adaptive policy and test checklist](adaptive-network-playout.md): 80–300 ms
network target, 64-packet capacity and 340 ms partial lifetime. The fixed-policy
tests below remain useful regressions. Live clock correction is described in
[clock discipline](../architecture/clock-discipline.md).

The media envelope uses magic RLYD, version 1, zero flags, fragment index/count,
a 16-byte stream UUID, big-endian UInt32 sequence, UInt16 total payload bytes and
two reserved zero bytes. Its 32-byte header plus at most 960 payload bytes fits
within the provisional 1,152-byte application ceiling. Stereo 10 ms Float32 PCM
uses four fragments. Only authenticated DTLS messages may reach this parser.

Reassembly validates the negotiated payload length and stream identity. It keeps
at most 24 partial packets for at most 120 ms; duplicate fragments do not extend
the original deadline. Completed duplicates are rejected by the playout layer.

The playout policy uses local monotonic time and a fixed 10 ms audio quantum.
Initial buffering is 80 ms, with a 32-packet reorder window. Every deadline
advances: missing audio produces one quantum of silence, and late audio is ignored.
A worker stall skips expired deadlines rather than dumping a catch-up burst.
A jump beyond the window reanchors to fresh audio and buffers again. This bounds
latency growth but does not implement continuous sample-rate drift correction.
Silence is the initial concealment policy; it prevents scheduling a missing chunk
as if it arrived on time, but cannot restore lost sound or guarantee imperceptible
loss. Both tuning and improved concealment remain device-evaluation work.

Tests use exact payloads and a fake clock for fragmentation, reorder, duplicate,
malformed input, wrong streams, expiry, storage bounds, sequence wrap, worker
stalls and 100,000 simulated intervals. No test assumes datagrams arrive in order.
These pure rules live in RelayCore; socket and audio-device ownership stay outside.
