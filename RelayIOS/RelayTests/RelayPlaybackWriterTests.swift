import Foundation
import RelayCore
import Testing
@testable import Relay

struct RelayPlaybackWriterTests {
    private let format = RelayAudioFormat(sampleRateHz: 48_000, channelCount: 1,
        channelLayout: .mono, framesPerPacket: 480)

    private func packet(_ sequence: UInt32) -> RelayPacket {
        let samples = [Float](repeating: 0.25, count: 480)
        return RelayPacket(type: .audio, sequence: sequence, payload: samples.withUnsafeBytes { Data($0) })
    }

    @Test func videoConcealsOnlyBeforeDiscardAndPreservesFullRepair() throws {
        let metrics = RelayMetricsCollector(endpoint: .iosEndpoint)
        let writer = RelayIOSPlaybackWriter(metrics: metrics)
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video,
                                      recoverLateTails: true)
        writer.attach(ring, format: format, priority: .video, observationQueue: .main) {}
        defer { writer.detach() }
        var clock = RelayDeadlinePlayout(payloadBytes: format.maximumPayloadBytes, targetPackets: 3)
        _ = clock.insert(packet(0), now: 0)
        _ = clock.insert(packet(1), now: 0)
        for ms in [30, 40, 50] {
            let slot = clock.pop(now: UInt64(ms) * 1_000_000)
            writer.enqueue(try #require(slot))
        }
        #expect(metrics.snapshot().counters.mediaEvents?["continuationSlotsQueued"] == 1)
        writer.offerRepair(packet(2), validThrough: .max)
        var out = [Float](repeating: 0, count: 240)
        #expect(ring.render(frameCount: 240, left: &out) == 240)
        #expect(ring.repairedWholePackets == 1)
        writer.discardBufferedAudio()
        for ms in [60, 70, 80] {
            let slot = clock.pop(now: UInt64(ms) * 1_000_000)
            writer.enqueue(try #require(slot))
        }
        #expect(ring.render(frameCount: 240, left: &out) == 240)
        #expect(out.allSatisfy { $0 == 0 })
        #expect(metrics.snapshot().counters.mediaEvents?["continuationSlotsQueued"] == 1)
    }

    @Test func blockedObservationCannotHoldBackPCMOrLateRepair() throws {
        let metrics = RelayMetricsCollector(endpoint: .iosEndpoint)
        let writer = RelayIOSPlaybackWriter(metrics: metrics, observationInterval: 0)
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        let control = DispatchQueue(label: "test.playback.observation", qos: .userInitiated)
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let observationDone = DispatchSemaphore(value: 0)
        writer.attach(ring, format: format, observationQueue: control) {
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
            observationDone.signal()
        }
        defer { writer.detach(); release.signal() }

        var deadlines = RelayDeadlinePlayout(payloadBytes: format.maximumPayloadBytes, targetPackets: 3)
        _ = deadlines.insert(packet(0), now: 0)
        _ = deadlines.insert(packet(2), now: 1)
        let slot0 = deadlines.pop(now: 30_000_000)
        writer.enqueue(try #require(slot0))
        try #require(entered.wait(timeout: .now() + 2) == .success)
        let slot1 = deadlines.pop(now: 40_000_000)
        writer.enqueue(try #require(slot1))
        writer.offerRepair(packet(1), validThrough: 0)
        writer.offerRepair(packet(1), validThrough: .max)
        let slot2 = deadlines.pop(now: 50_000_000)
        writer.enqueue(try #require(slot2))
        // The observer remains blocked through the first real render.
        var samples = [Float](repeating: 0, count: 240)
        for _ in 0..<4 {
            let count = ring.render(frameCount: 240, left: &samples)
            #expect(count == 240)
            #expect(samples.allSatisfy { abs($0 - 0.25) < 0.0001 })
        }
        #expect(ring.repairedWholePackets == 1)
        #expect(ring.firstPrimeFrames == 1440)
        #expect(ring.snapshot().underruns == 0)
        #expect(observationDone.wait(timeout: .now()) == .timedOut)
        let counts = metrics.snapshot().counters
        #expect(counts.mediaEvents?["lateRepairSubmissions"] == 1)
        #expect(counts.pipelineTimings?["audioPlaybackEnqueue"]?.sampleCount == 3)
        #expect(counts.pipelineTimings?["audioPlaybackQueueWait"]?.sampleCount == 3)
        #expect(counts.pipelineTimings?["audioPlaybackPCMWrite"]?.sampleCount == 3)
    }

    @Test func queuedObservationsCoalesceAndPauseDetachesOldRing() throws {
        let writer = RelayIOSPlaybackWriter(metrics: .init(endpoint: .iosEndpoint), observationInterval: 0)
        let old = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        let next = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        let control = DispatchQueue(label: "test.playback.coalescing", qos: .userInitiated)
        let release = DispatchSemaphore(value: 0), observed = DispatchSemaphore(value: 0)
        control.async { _ = release.wait(timeout: .now() + 5) }
        defer { writer.detach(); release.signal() }
        writer.attach(old, format: format, observationQueue: control) { observed.signal() }
        var deadlines = RelayDeadlinePlayout(payloadBytes: format.maximumPayloadBytes, targetPackets: 3)
        _ = deadlines.insert(packet(0), now: 0)
        let slot = deadlines.pop(now: 30_000_000)
        let output = try #require(slot)
        for _ in 0..<10 { writer.enqueue(output) }
        release.signal()
        try #require(observed.wait(timeout: .now() + 2) == .success)
        control.sync {}
        #expect(observed.wait(timeout: .now()) == .timedOut)

        writer.detach()
        writer.enqueue(output)
        writer.attach(next, format: format, observationQueue: control) {}
        writer.enqueue(output)
        #expect(old.snapshot().queuedFrames == 4800)
        #expect(next.snapshot().queuedFrames == 480)
        writer.discardBufferedAudio()
        var samples = [Float](repeating: 0, count: 240)
        _ = next.render(frameCount: 240, left: &samples)
        #expect(next.snapshot().queuedFrames == 0)
    }
}
