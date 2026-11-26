# Device ranking policy

The shared pure `RelayDeviceRanking` service feeds both the main device list and
the quick-connect sheet through the dashboard store.

Weights are 40% successful-connection recency, 25% frequency, 20% reliability and
15% explicit selection. Recency has a seven-day half-life; preference has a
three-day half-life. Frequency is log-scaled and saturates at 60 successes in the
rolling 30-day window. Reliability uses eight success and two failure priors.
These numeric defaults are PROVISIONAL, configurable policy rather than measured
optimal settings. Negative elapsed time clamps to zero.

Available devices precede unavailable devices, then explicit pins take precedence.
Equal scores resolve by identifier; previously ordered devices only overtake
after a three-point improvement. Stable insertion avoids a non-transitive sort
comparator. During a frozen presentation the existing order survives, with new
identities appended; eligibility must still disable unavailable suggestions.

History stores at most 64 device records and 30 daily buckets per record, with
counters capped at 1,000 per day. Credentials never enter this file. Unknown or
corrupt archives reset safely; failed writes retain usable in-memory history and
return failure for the presentation layer to report. Explicit forgetting removes
the record and preferred flag. Trust belongs to authenticated pairing, not ranking.

Tests cover 1/2/7 devices, deterministic ties, new-device eligibility, pins,
availability, revoked trust, cooldown, decay, bounded history, frozen duplicate
events, corrupt archives, failed writes, persistence round-trip and forgetting.

## Integration update — 2026-11-26

The dashboard and quick-connect sheet now consume the same ordering. Explicit
pinning supports a new device with no connection history by creating an empty
record; it does not increment success or preference-selection counters. A unit
test protects this distinction. See `ios-dashboard-implementation.md` for popup
cooldown, lifecycle and device acceptance checks.
