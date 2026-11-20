# Audit item 9 — live capture no longer waits for the UI thread

Previously the conversion timer waited for a one-slot handoff semaphore, then
enqueued a batch on MainActor. A busy UI left capture slots occupied, delayed
audio and could fill the capture ring even when conversion and networking were
otherwise fast enough. The sender's own bounded queue did not remove that upstream
dependency.

Now the conversion worker calls a Sendable packet sink directly. The sink captures
the specific stream's `RelayDatagramSender`, whose bounded admission is already
thread-safe. It does not access mutable MainActor transport state, UI, connection
properties or the sender of a newer stream. Stop closes sender admission and waits
for the capture worker before freeing capture storage. A racing late batch can only
reach its old, closed sender. Source lifecycle and error presentation remain on
MainActor; the HAL callback still only copies into preallocated bounded slots.

`captureHandoff` now measures synchronous worker-to-sender admission time; it no
longer measures a UI dispatch wait. Compare this stage only with the correct build
identity. It is not a send-completion or one-way latency metric.

The production conversion preparation is separated from HAL device creation so
tests can supply synthetic buffers through the same copy/ring/conversion/frameizer
path without capture permission or muting Mac audio. `RelayCaptureDeliveryTests`
deliberately blocks MainActor while four stereo batches must be converted and
delivered on the worker. It verifies all 16 packet sequences and exact stereo PCM,
then confirms that stop prevents later delivery and worker restart. The former
MainActor handoff cannot satisfy this test while MainActor is blocked.

Validation on 2026-11-20: both Mac capture-delivery tests passed with no runtime
warnings. The test never creates a Core Audio tap or changes the Mac's audio route.

This does not move control messages, error UI, permissions or audio-device lifecycle
off MainActor. Severe conversion overload and network stalls still use bounded
failure/drop policies. Physical long-run listening remains a separate acceptance
check; this test establishes scheduling independence, not a fix for 2.4 GHz.
