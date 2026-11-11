# Sender overload and stale completions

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
