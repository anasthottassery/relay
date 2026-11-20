# Audit item 8 — bounded Mac listener recovery

The failed listener is retired and recreated. Automatic retry delays are 1, 2 and
4 seconds; persistent failure ends with an actionable manual-retry status. Reaching
TCP listening readiness alone does not replenish the budget, which prevents rapid
ready/failure loops. A validated peer or explicit user retry resets the budget.
Keychain/pairing-secret failures are reported rather than repeatedly prompting.

`RelayListenerRetryPolicy` issues a unique token for each scheduled attempt. Reset,
stop and manual retry invalidate tokens; cancelling a DispatchWorkItem alone is
not relied on to suppress work already enqueued. Old listener callbacks also keep
their identity guard. Failure recovery preserves any active peer; incoming sockets
still cannot replace it. Manual Retry refuses to evict an active/handshaking peer.

**Retry Nearby Discovery** now invokes an actual retry operation. If the listener
is waiting, it is cancelled and replacement waits for that listener's cancellation
callback. A nil/failed listener starts immediately. Stop cancels pending work and
prevents resurrection. Pairing rotation cancels old retries and loads the new key
when binding the replacement listener. Recovery does not reset pairing or restart
audio capture.

Core tests simulate repeated failure, duplicate scheduling, cancellation and stale
retry tokens. Mac integration tests occupy a real TCP port to force bind failure,
then verify automatic recovery after it is freed, no retry after stop, and manual
recovery after all automatic retries are exhausted. Test listeners use ephemeral
ports and injected secrets; user pairing and the production port are untouched.

Validation on 2026-11-20: all three Mac listener tests passed, together with the
two session-validation and two capture-delivery regressions. The temporary port
blockers install a connection handler before starting, so their `.ready` state
establishes an actual bind conflict. Both shared retry-policy tests also passed.

The retry counts/timing are **PROVISIONAL** product policy; boundedness and stale
callback rejection are **LOCKED**. This repairs discovery/listener lifecycle. It
does not reconnect an already lost iPhone stream or solve paused-session network
failure (deferred audit item 3).

Apple describes [listener failure as fatal](https://developer.apple.com/documentation/network/nwlistener/state-swift.enum/failed(_:)):
the failed instance must be replaced, not treated as ready to listen again.
