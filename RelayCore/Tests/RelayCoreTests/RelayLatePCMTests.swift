import Foundation
import XCTest
@testable import RelayCore

final class RelayLatePCMTests: XCTestCase {
    private func packet(_ sequence: UInt32, value: Float = 0.25, frames: Int = 480, stereo: Bool = false) -> RelayPacket {
        let samples = (0..<(frames * (stereo ? 2 : 1))).map { $0.isMultiple(of: 2) || !stereo ? value : -value }
        return RelayPacket(type: .audio, sequence: sequence, payload: samples.withUnsafeBytes { Data($0) })
    }

    private func miss(_ sequence: UInt32, frames: Int = 480, stereo: Bool = false) -> RelayDeadlinePlayout.Output {
        .init(packet: packet(sequence, value: 0, frames: frames, stereo: stereo), concealed: true, retainedPartialFrames: 0)
    }

    #if DEBUG
    func testTraceSeparatesLateFullAndInvalidRepairOffers() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        for id in UInt32(0)...7 { XCTAssertTrue(ring.write(miss(id))) }
        var partial = packet(8)
        partial.mediaGrantID = 9
        XCTAssertTrue(ring.write(.init(packet: partial, concealed: true, retainedPartialFrames: 240)))
        var left = [Float](repeating: 0, count: 600)
        XCTAssertEqual(ring.render(frameCount: 600, left: &left), 600)
        XCTAssertFalse(ring.offerRepair(packet(0)))
        XCTAssertFalse(ring.offerRepair(packet(1)))
        for id in UInt32(2)...5 { XCTAssertTrue(ring.offerRepair(packet(id))) }
        XCTAssertFalse(ring.offerRepair(packet(6)))
        XCTAssertFalse(ring.offerRepair(packet(7, frames: 479)))
        XCTAssertFalse(ring.offerRepair(packet(8)))
        let trace = try XCTUnwrap(ring.stoppedPacketTrace())
        XCTAssertEqual(trace.rowsV1.map(\.admission), [.tooLate, .tooLate, .primary, .primary,
                                                    .primary, .primary, .full, .invalid, .grantMismatch])
    }

    func testTraceFollowsActualCopiesConsumptionDiscardsAndPausedRings() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        XCTAssertTrue(ring.write(miss(11)))
        XCTAssertTrue(ring.write(.init(packet: packet(12), concealed: true, retainedPartialFrames: 240)))
        XCTAssertTrue(ring.write(miss(13)))
        ring.traceTreatment(13, kind: .continuation)
        XCTAssertTrue(ring.write(miss(14)))
        XCTAssertTrue(ring.offerRepair(packet(11)))
        XCTAssertTrue(ring.offerRepair(packet(12)))
        var left = [Float](repeating: 0, count: 240)
        XCTAssertEqual(ring.render(frameCount: 240, left: &left), 240)
        let consumed = Int(ring.snapshot().consumedFrames)
        ring.traceExpiredOffer(13)
        XCTAssertTrue(ring.offerRepair(packet(14)))
        ring.requestDiscard()
        XCTAssertEqual(ring.render(frameCount: 240, left: &left), 0)
        let result = try XCTUnwrap(ring.stoppedPacketTrace())
        XCTAssertEqual(result.rowsV1.map(\.repair), [.whole, .partial, .none, .none])
        XCTAssertEqual(result.rowsV1.map(\.consumedFrames), [consumed, 0, 0, 0])
        XCTAssertEqual(result.rowsV1.map(\.discardedFrames), [480 - consumed, 480, 480, 480])
        XCTAssertEqual(result.rowsV1.map(\.offer), [.queued, .queued, .expired, .queued])
        XCTAssertEqual(result.rowsV1.map(\.fill), [.empty, .partial, .continuation, .empty])
        let metrics = RelayMetricsCollector(endpoint: .iosEndpoint)
        let id = UUID()
        let report = RelayMediaMonitor(streamID: id).report
        metrics.recordStoppedRender(result, streamID: id)
        metrics.publishMediaStream(report)
        XCTAssertEqual(metrics.snapshot().counters.lastMediaStream?.packetRender, result)
        let next = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        XCTAssertTrue(next.write(miss(15)))
        metrics.recordStoppedRender(try XCTUnwrap(next.stoppedPacketTrace()), streamID: id)
        metrics.publishMediaStream(report)
        XCTAssertEqual(metrics.snapshot().counters.lastMediaStream?.packetRender?.rowsV1.map(\.sequence), [11,12,13,14,15])
        metrics.publishMediaStream(RelayMediaMonitor(streamID: UUID()).report)
        XCTAssertNil(metrics.snapshot().counters.lastMediaStream?.packetRender)
        metrics.beginRun()
        metrics.publishMediaStream(report)
        XCTAssertNil(metrics.snapshot().counters.lastMediaStream?.packetRender)
    }
    #endif

    func testLateTailKeepsConsumedAndFilterFramesAndFitsExactlyInTheSlot() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        for frames in [441, 480] {
            let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: frames, priority: .video,
                                          recoverLateTails: true)
            for seq in UInt32(0)..<4 { XCTAssertTrue(ring.write(miss(seq, frames: frames, stereo: true))) }
            // Two callbacks must span at least one full slot, including
            // the odd final frame of a 441-frame packet at 44.1 kHz.
            let n = (frames + 1) / 2
            var left = [Float](repeating: 0, count: n), right = left
            XCTAssertEqual(ring.render(frameCount: n, left: &left, right: &right), n)
            let before = ring.snapshot()
            XCTAssertTrue(ring.offerRepair(packet(0, frames: frames, stereo: true)))
            XCTAssertEqual(ring.snapshot().queuedFrames, before.queuedFrames)
            XCTAssertEqual(ring.render(frameCount: n, left: &left, right: &right), n)
            XCTAssertEqual(left.first, 0)
            XCTAssertEqual(left[n / 2], 0.25, accuracy: 0.0001)
            XCTAssertEqual(left, right.map { -$0 })
            XCTAssertEqual(ring.repairedTailFrames, UInt64(frames - 32) - before.consumedFrames)
            XCTAssertEqual(ring.repairedTailPackets, 1)
            #if DEBUG
            let repair = try XCTUnwrap(ring.stoppedPacketTrace()?.rowsV1.first)
            XCTAssertEqual(repair.repair, .tail)
            XCTAssertEqual(repair.replacedFrames, Int(ring.repairedTailFrames))
            XCTAssertEqual(repair.sequence, 0)
            #endif
            XCTAssertEqual(ring.repairedWholePackets, 0)
            XCTAssertEqual(ring.repairedPartialPackets, 0)
            XCTAssertFalse(ring.offerRepair(packet(0, frames: frames, stereo: true)))
            XCTAssertEqual(ring.render(frameCount: n, left: &left, right: &right), n)
            XCTAssertTrue(left.allSatisfy { $0 == 0 })
        }
    }

    func testTailAcrossStorageWrapProtectsLookaheadAndNeverRevivesDiscardedAudio() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let repairs = RelayPCMRepairs(packetFrames: 480, channels: 1, ringFrames: 960, allowTails: true)
        var samples = [Float](repeating: 0, count: 1024)
        repairs.remember(miss(1), start: 800)
        XCTAssertTrue(repairs.offer(packet(1), tail: 900))
        repairs.apply(to: &samples, mask: 1023, tail: 904, lookahead: 32)
        XCTAssertTrue(samples[800..<936].allSatisfy { $0 == 0 })
        XCTAssertEqual(samples[936], 0.25 / 48, accuracy: 0.00001)
        XCTAssertTrue(samples[984...].allSatisfy { $0 == 0.25 })
        XCTAssertTrue(samples[..<256].allSatisfy { $0 == 0.25 })
        XCTAssertEqual(samples[256], 0)
        repairs.remember(miss(2), start: 1280)
        XCTAssertTrue(repairs.offer(packet(2), tail: 1290))
        repairs.apply(to: &samples, mask: 1023, tail: 1760, lookahead: 0)
        XCTAssertEqual(repairs.appliedTails, 1)
        repairs.remember(.init(packet: packet(3), concealed: true, retainedPartialFrames: 240), start: 1760)
        XCTAssertFalse(repairs.offer(packet(3), tail: 1800))
        repairs.remember(miss(4), start: 2240)
        XCTAssertFalse(repairs.offer(packet(4), tail: 2680))
    }

    func testOnlyHolesAreEligibleAndPartialGrantMustMatch() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        var partial = packet(.max, value: 0)
        partial.mediaGrantID = 10
        XCTAssertTrue(ring.write(.init(packet: partial, concealed: true, retainedPartialFrames: 120)))
        XCTAssertTrue(ring.write(miss(0)))
        XCTAssertTrue(ring.write(.init(packet: packet(1), concealed: false, retainedPartialFrames: 0)))
        XCTAssertFalse(ring.offerRepair(packet(1)))
        XCTAssertFalse(ring.offerRepair(packet(0, frames: 479)))
        var late = packet(.max)
        late.mediaGrantID = 11
        XCTAssertFalse(ring.offerRepair(late))
        late.mediaGrantID = 10
        XCTAssertTrue(ring.offerRepair(packet(0)))
        XCTAssertFalse(ring.offerRepair(packet(0)))
        XCTAssertTrue(ring.offerRepair(late))
        XCTAssertEqual(ring.repairedWholePackets, 0)
        XCTAssertEqual(ring.snapshot().queuedFrames, 1440)
        var out = [Float](repeating: 0, count: 240)
        for _ in 0..<4 {
            XCTAssertEqual(ring.render(frameCount: 240, left: &out), 240)
            XCTAssertTrue(out.allSatisfy { abs($0 - 0.25) < 0.0001 })
        }
        XCTAssertEqual(ring.repairedPartialPackets, 1)
        XCTAssertEqual(ring.repairedWholePackets, 1)
        XCTAssertFalse(ring.offerRepair(late))
        let continuity = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .continuity)
        XCTAssertTrue(continuity.write(miss(2)))
        XCTAssertFalse(continuity.offerRepair(packet(2)))
    }

    func testReadAheadAlreadyTouchedNextSlotAndCannotBeOverwritten() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        for i in 0..<4 { XCTAssertTrue(ring.write(miss(UInt32(i)))) }
        var out = [Float](repeating: 0, count: 465)
        XCTAssertEqual(ring.render(frameCount: 465, left: &out), 465)
        XCTAssertFalse(ring.offerRepair(packet(0))) // already consumed
        XCTAssertTrue(ring.offerRepair(packet(1))) // starts at 480, inside sinc window
        XCTAssertEqual(ring.render(frameCount: 465, left: &out), 465)
        XCTAssertEqual(ring.repairedWholePackets, 0)
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
    }

    func testSixLatePacketsCanExhaustRepairSlotsBeforeTheNextRender() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        // Reproduce the *shape* of the channel 1 burst at 958...963. These
        // cursors are synthetic. The field trace did not record their values.
        func burst(advanceBeforeOffers: Bool, reserve: Bool = false) -> ([Bool], [Float]) {
            let repairs = RelayPCMRepairs(packetFrames: 480, channels: 1, ringFrames: 11_520,
                                          allowTails: true, useReserve: reserve)
            var samples = [Float](repeating: 0, count: 16_384)
            let tail: UInt64 = 956
            for n in 0..<6 {
                let output = RelayDeadlinePlayout.Output(packet: packet(UInt32(958 + n), value: 0),
                    concealed: true, retainedPartialFrames: n == 0 ? 240 : 0)
                repairs.remember(output, start: UInt64(n * 480))
            }
            let offers = (0..<6).map { n in
                repairs.offer(packet(UInt32(958 + n)), tail: advanceBeforeOffers ? tail : 0)
            }
            repairs.apply(to: &samples, mask: 16_383, tail: tail, lookahead: 32)
            XCTAssertEqual(repairs.appliedTails, 1)
            XCTAssertEqual(repairs.appliedTailFrames, 452)
            XCTAssertEqual(repairs.appliedWhole, advanceBeforeOffers || reserve ? 3 : 1)
            XCTAssertEqual(repairs.appliedPartial, 0)
            return (offers, samples)
        }

        let waiting = burst(advanceBeforeOffers: false)
        let advanced = burst(advanceBeforeOffers: true)
        let candidate = burst(advanceBeforeOffers: false, reserve: true)
        XCTAssertEqual(candidate.0, Array(repeating: true, count: 6))
        XCTAssertEqual(candidate.1, advanced.1)
        XCTAssertEqual(waiting.0, [true, true, true, true, false, false])
        XCTAssertEqual(advanced.0, [false, false, true, true, true, true])
        XCTAssertEqual(waiting.1.prefix(4 * 480), advanced.1.prefix(4 * 480))
        XCTAssertTrue(waiting.1[1920..<2880].allSatisfy { $0 == 0 })
        XCTAssertTrue(advanced.1[1920..<2880].allSatisfy { $0 == 0.25 })
    }

    func testReservePreservesTheFirstFourCopiesAcrossWrapAndRetiresTheRest() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        for frames in [441, 480] {
            let repairs = RelayPCMRepairs(packetFrames: frames, channels: 2, ringFrames: 24 * frames, allowTails: true)
            var samples = [Float](repeating: 0, count: 32_768)
            for round in 0..<12 {
                let start = UInt64(round * 7 * frames)
                for n in 0..<7 {
                    let id = UInt32(round * 7 + n)
                    repairs.remember(miss(id, frames: frames, stereo: true), start: start + UInt64(n * frames))
                    XCTAssertEqual(repairs.offer(packet(id, frames: frames, stereo: true), tail: start), n < 6)
                }
                samples.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                repairs.apply(to: &samples, mask: 16_383, tail: start, lookahead: 0)
                repairs.apply(to: &samples, mask: 16_383, tail: start, lookahead: 0)
                XCTAssertEqual(repairs.appliedWhole, UInt64(4 * (round + 1)))
                for n in 0..<(7 * frames) {
                    let i = ((Int(start) + n) & 16_383) * 2
                    XCTAssertEqual(samples[i], n < 4 * frames ? 0.25 : 0)
                    XCTAssertEqual(samples[i + 1], -samples[i])
                }
            }
        }
    }

    func testDiscardInvalidatesReserveCandidatesBeforeNewWrites() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video, recoverLateTails: true)
        for id in UInt32(0)...6 {
            XCTAssertTrue(ring.write(miss(id)))
            XCTAssertEqual(ring.offerRepair(packet(id)), id < 6)
        }
        ring.requestDiscard()
        for id in UInt32(7)...11 { XCTAssertTrue(ring.write(packet(id, value: -0.5).payload)) }
        var left = [Float](repeating: 0, count: 480)
        XCTAssertEqual(ring.render(frameCount: 480, left: &left), 480)
        XCTAssertTrue(left.allSatisfy { abs($0 + 0.5) < 0.0001 })
        XCTAssertEqual(ring.repairedWholePackets + ring.repairedTailPackets, 0)
        #if DEBUG
        let trace = try XCTUnwrap(ring.stoppedPacketTrace())
        XCTAssertEqual(trace.rowsV1.map(\.admission), [.primary, .primary, .primary, .primary, .reserve, .reserve, .full])
        #endif
    }

    func testBacklogDiscardRejectsPublishedAndPendingRepairsAndLimitsBurstWork() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        for i in UInt32(0)..<6 { XCTAssertTrue(ring.write(miss(i))) }
        for i in UInt32(0)..<4 { XCTAssertTrue(ring.offerRepair(packet(i))) }
        XCTAssertFalse(ring.offerRepair(packet(4)))
        ring.requestDiscard()
        XCTAssertFalse(ring.offerRepair(packet(5)))
        for i in UInt32(6)..<10 { XCTAssertTrue(ring.write(packet(i, value: -0.5).payload)) }
        var out = [Float](repeating: 0, count: 240)
        XCTAssertEqual(ring.render(frameCount: 240, left: &out), 240)
        XCTAssertTrue(out.allSatisfy { abs($0 + 0.5) < 0.0001 })
        XCTAssertEqual(ring.repairedWholePackets, 0)
    }

    func testStereoRepairsAcrossStorageWrapAtBothRates() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        for frames in [441, 480] {
            let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: frames, priority: .video)
            var l = [Float](repeating: 0, count: frames), r = l
            for seq in UInt32(0)..<120 {
                XCTAssertTrue(ring.write(miss(seq, frames: frames, stereo: true)))
                XCTAssertTrue(ring.offerRepair(packet(seq, frames: frames, stereo: true)))
                if seq < 2 { continue }
                XCTAssertEqual(ring.render(frameCount: frames, left: &l, right: &r), frames)
                XCTAssertTrue(l.allSatisfy { abs($0 - 0.25) < 0.0001 })
                XCTAssertTrue(r.allSatisfy { abs($0 + 0.25) < 0.0001 })
            }
            XCTAssertEqual(ring.repairedWholePackets, 120)
        }
    }

    func testConcurrentRepairsKeepStereoPairsIntact() throws {
        try stressRepairs(recoverLateTails: false)
        try stressRepairs(recoverLateTails: true)
    }

    private func stressRepairs(recoverLateTails: Bool) throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video,
                                      recoverLateTails: recoverLateTails)
        let finished = DispatchSemaphore(value: 0)
        let stop = DispatchTime.now() + 12
        DispatchQueue.global(qos: .userInitiated).async {
            defer { finished.signal() }
            var left = [Float](repeating: 0, count: 240), right = left
            while ring.snapshot().consumedFrames < 480 * 490 && DispatchTime.now() < stop {
                let count = ring.render(frameCount: 240, left: &left, right: &right)
                if count == 0 { Thread.sleep(forTimeInterval: 0.0001) }
                for i in 0..<count where left[i] != -right[i] {
                    XCTFail("Torn stereo pair")
                    return
                }
            }
        }
        for i in UInt32(0)..<500 {
            let output = miss(i, stereo: true)
            while !ring.write(output) {
                if DispatchTime.now() >= stop { return XCTFail("Producer stalled") }
                Thread.sleep(forTimeInterval: 0.0001)
            }
            _ = ring.offerRepair(packet(i, stereo: true))
        }
        XCTAssertEqual(finished.wait(timeout: stop), .success)
        XCTAssertGreaterThanOrEqual(ring.snapshot().consumedFrames, 480 * 490)
        XCTAssertGreaterThan(ring.repairedWholePackets, 0)
    }

    /// Compare unchanged deadlines, repaired audio and a sample-aligned reference
    /// on identical 5 ms callbacks. Hold consecutive packets until the network
    /// has already emitted one or two silent slots at the 100 ms target.
    func testShortBurstsRestoreTheReferenceWithoutMovingAnySamples() throws {
        try compareBursts(includeTooLatePackets: false)
        try compareBursts(includeTooLatePackets: true)
    }

    private func compareBursts(includeTooLatePackets: Bool) throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let old = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        let repaired = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        let ideal = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: .video)
        var deadlines = RelayDeadlinePlayout(payloadBytes: 1920, targetPackets: 10, capacity: 64,
                                            correctClockDrift: true, maximumTargetPackets: 10)
        let source = (0..<401).map { packet(UInt32($0), value: Float(1 + $0 % 15) / 16) }
        var next = 0, misses = 0, changedCallbacks = 0
        var a = [Float](repeating: 0, count: 240), b = a, c = a
        for ms in stride(from: 0, through: 4_000, by: 5) {
            let now = UInt64(ms) * 1_000_000
            let phase = ms % 500
            // Drift feedback can move a deadline just past a 5 ms tick.
            // Deliver on the next tick, after one or two actual misses.
            let held = includeTooLatePackets && ms % 1000 >= 500 ? 120 : 110
            if !(200..<(200 + held)).contains(phase) {
                while next <= ms / 10 {
                    let packet = source[next]
                    if deadlines.insert(packet, now: now) == .late, !repaired.offerRepair(packet) {
                        // Depending on fractional position, either the producer
                        // sees a consumed slot or the consumer rejects lookahead.
                        XCTAssertTrue(includeTooLatePackets && packet.sequence % 100 == 70)
                    }
                    next += 1
                }
            }
            while let output = deadlines.pop(now: now) {
                if output.concealed { misses += 1 }
                XCTAssertTrue(old.write(output.packet.payload))
                XCTAssertTrue(repaired.write(output))
                // At 120 ms the first slot has already fed the 32-tap filter
                // on the preceding callback. The original silence must stand.
                let tooLate = includeTooLatePackets && output.packet.sequence % 100 == 70
                let reference = tooLate ? Data(count: 1920) : source[Int(output.packet.sequence)].payload
                XCTAssertTrue(ideal.write(reference))
            }
            let count = old.render(frameCount: 240, left: &a)
            XCTAssertEqual(repaired.render(frameCount: 240, left: &b), count)
            XCTAssertEqual(ideal.render(frameCount: 240, left: &c), count)
            if a != c { changedCallbacks += 1 }
            if b != c { return XCTFail("Waveform or sample timing changed at \(ms) ms") }
            XCTAssertEqual(old.snapshot().consumedFrames, repaired.snapshot().consumedFrames)
            XCTAssertEqual(old.snapshot().queuedFrames, repaired.snapshot().queuedFrames)
        }
        XCTAssertEqual(misses, includeTooLatePackets ? 12 : 8)
        XCTAssertGreaterThan(changedCallbacks, 0)
        XCTAssertEqual(repaired.repairedWholePackets, 8)
        XCTAssertEqual(old.firstPrimeFrames, repaired.firstPrimeFrames)
        XCTAssertEqual(repaired.snapshot().underruns, 0)
    }
}
