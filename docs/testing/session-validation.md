# Audit item 5 — bounded application-session validation

TLS readiness authenticates possession of the pairing secret. Relay compatibility
requires a matching-version Hello exchange as a separate step. Both endpoints
reject incompatible decoded protocol versions and count a connection failure.
Mac has a five-second post-TLS Hello deadline; iPhone has a five-second matching
HelloAck deadline. These are separate from the existing eight-second TLS deadline.
Application audio/negotiation messages cannot establish a session before Hello.
After rejection, each endpoint also discards remaining frames in that same TCP
read and does not schedule another receive on the retired connection. The Mac
regression appends a valid Hello after an incompatible one in one send; it must
not resurrect the peer slot or publish a ready state.

Timeout and mismatch teardown release the peer slot and preserve pairing. The
timeout callback checks connection identity, so an old attempt cannot close a new
one. Mac's explicit stopServer also retires the listener and peer for deterministic
teardown. Status text tells users to update both apps or reconnect, not reset trust
as a default response to a compatibility problem.

`RelaySessionValidationTests` uses real localhost TLS and an injected test secret
on an ephemeral port, leaving the user's Keychain untouched. One authenticated
client stays silent; another sends an incompatible Hello. Each must close without
an acknowledgement, and a subsequent compatible client must connect on the same
listener. The iOS counterpart remains covered by `RelayConnectionTests`, including
incompatible HelloAck and cancel-then-reconnect with stale callbacks.

Validation: both Mac integration tests passed on 2026-11-20 with no runtime
warnings. The test listener waits for `.ready` before exposing an ephemeral port;
an allocated listener can report port zero before it has actually bound.

The first successful iPhone-to-Mac audio proof of concept remains achieved. This
increment concerns control-session admission, not audio quality or Wi-Fi recovery.
