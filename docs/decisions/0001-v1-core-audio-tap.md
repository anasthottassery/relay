# ADR 0001 — Keep the Core Audio tap for Relay V1

**Accepted** on `scratch/relay-v1-roadmap`. The primary journey is listening
to Mac audio on an iPhone. The original successful iPhone-to-Mac transmission
remains an achieved milestone.

## Decision

| Status | Scope |
| --- | --- |
| LOCKED | V1 uses the existing consent-based Core Audio process tap. Starting sharing is explicit. Captured apps are silent locally during sharing and regain sound on stop or connection loss. |
| PROVISIONAL | The private aggregate and `mutedWhenTapped` implement that behavior. The receiver's adaptive deadline policy is adjustable against playback and latency evidence. |
| EXPERIMENTAL, frozen | The selectable Relay Output device remains isolated in `tools/RelayVirtualOutput`. Leave it out of both app builds, installers, routing and fallback logic. |
| OPEN | Future driver integration, distribution channel, installer lifecycle and release approval. |

## Why

Users still report intermittent 2.4 GHz breakup. A virtual output would
replace the Mac capture source. It would leave the path from sender through
Wi-Fi, packet reconstruction and iPhone rendering to be validated. The
[paired timing study](../testing/media-delivery-scheduling.md) measured bursts
after regular Mac submission. The [adaptive playout runs](../testing/adaptive-network-playout.md)
show partial improvement and include pauses. Prioritize repeatable diagnosis
and listening quality before adding a second capture path.

Keeping the tap preserves the current permission flow and system privacy UI.
V1 will not present Relay as a selectable macOS Sound output. A system-wide
HAL plug-in would add installation, upgrade, removal and recovery work and
conflict with the single-bundle requirements of [Mac App Store review, section 2.4.5](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility).
This decision makes no guarantee of App Store acceptance.

## Preserving and revisiting the experiment

The annotated tag `prototype/virtual-output-v0.1.0` points at
`c7fea18b561ed83c8fdda2feb39086fd20345df6`. It preserves the source,
build scripts, tests and [review guide](../../tools/RelayVirtualOutput/README.md).
The ignored local binaries are rebuilt as a matched pair. Inspect the snapshot
without switching branches using `git show prototype/virtual-output-v0.1.0`.

Revisit if selectable system output becomes a product requirement. Before
integration, verify actual registration, authorized handoff, privacy indicators,
route restoration on failure and removal on a test Mac. The prototype passed
offline tests only. Reassess distribution and compare latency and reliability
against the tap before making a new decision.
