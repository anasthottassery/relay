import XCTest
@testable import RelayCore

/// Replays deterministic delivery timing, not a claim about every 2.4 GHz link.
final class RelayAdaptivePlayoutTests: XCTestCase {
    private struct Simulation {
        var concealed = 0
        var concealedAfterWarmup = 0
        var late = 0
        var outputs = 0
        var maximumQueued = 0
        var target = 0
        var adjustments: UInt64 = 0
        var addedDelay: UInt64 = 0
        var maximumTimelineDelayMilliseconds: Double = 0
    }

    private func packet(_ sequence: UInt32) -> RelayPacket {
        var value = sequence.littleEndian
        return RelayPacket(type: .audio, sequence: sequence,
                           payload: withUnsafeBytes(of: &value) { Data($0) })
    }

    /// One on-time packet establishes an anchor. Subsequent packets are held
    /// until the next delivery batch, making delay variation repeatable.
    private func simulate(batchMilliseconds: Int, adaptive: Bool,
                          startingSequence: UInt32 = 0, dropEvery: Int? = nil,
                          durationMilliseconds: Int = 20_000, sourcePPM: Double = 0) -> Simulation {
        var playout = RelayDeadlinePlayout(payloadBytes: 4, targetPackets: 8, capacity: 64,
                                          correctClockDrift: true,
                                          maximumTargetPackets: adaptive ? 30 : 8)
        var result = Simulation()
        var nextPacket = 0
        var lastOutput: UInt32?
        let sourceIntervalMilliseconds = 10 / (1 + sourcePPM / 1_000_000)
        for milliseconds in stride(from: 0, through: durationMilliseconds, by: 5) {
            let now = UInt64(milliseconds) * 1_000_000
            if milliseconds % batchMilliseconds == 0 {
                while Double(nextPacket) * sourceIntervalMilliseconds <= Double(milliseconds) {
                    let index = nextPacket
                    nextPacket += 1
                    if let dropEvery, index > 0, index % dropEvery == 0 { continue }
                    let sequence = startingSequence &+ UInt32(index)
                    if playout.insert(packet(sequence), now: now) == .late { result.late += 1 }
                }
            }
            while let output = playout.pop(now: now) {
                if let lastOutput {
                    XCTAssertEqual(output.packet.sequence, lastOutput &+ 1,
                                   "Delay growth must not replay or skip the sequence timeline")
                }
                lastOutput = output.packet.sequence
                result.outputs += 1
                let outputIndex = output.packet.sequence &- startingSequence
                let sourceTime = Double(outputIndex) * sourceIntervalMilliseconds
                result.maximumTimelineDelayMilliseconds = max(result.maximumTimelineDelayMilliseconds,
                                                               Double(milliseconds) - sourceTime)
                if output.concealed {
                    result.concealed += 1
                    if milliseconds > 1_000 { result.concealedAfterWarmup += 1 }
                } else {
                    XCTAssertEqual(output.packet.payload, packet(output.packet.sequence).payload)
                }
            }
            result.maximumQueued = max(result.maximumQueued, playout.queuedPackets)
            XCTAssertLessThanOrEqual(playout.queuedPackets, playout.capacity)
            XCTAssertLessThanOrEqual(playout.targetPackets, 30)
            XCTAssertLessThanOrEqual(abs(playout.clockCorrectionPPM), 2_000)
        }
        result.target = playout.targetPackets
        result.adjustments = playout.targetAdjustments
        result.addedDelay = playout.addedDelayNanoseconds
        return result
    }

    func testStableTwentyMillisecondBatchesKeepLowDelay() {
        let result = simulate(batchMilliseconds: 20, adaptive: true)
        XCTAssertGreaterThan(result.outputs, 1_900)
        XCTAssertEqual(result.concealed, 0)
        XCTAssertEqual(result.late, 0)
        XCTAssertEqual(result.target, 8)
        XCTAssertEqual(result.adjustments, 0)
        XCTAssertEqual(result.addedDelay, 0)
    }

    func testRepeatedMeasuredScaleBurstsConvergeWithoutRecurringConcealment() {
        for burst in [200, 260] {
            let fixed = simulate(batchMilliseconds: burst, adaptive: false)
            let adaptive = simulate(batchMilliseconds: burst, adaptive: true)
            XCTAssertGreaterThan(fixed.concealedAfterWarmup, 500)
            XCTAssertEqual(adaptive.concealedAfterWarmup, 0, "\(burst) ms delivery batches")
            XCTAssertLessThan(adaptive.concealed, fixed.concealed / 10)
            XCTAssertGreaterThan(adaptive.target, 8)
            XCTAssertLessThanOrEqual(adaptive.target, 30)
            XCTAssertEqual(adaptive.adjustments, 1, "One burst must not trigger one rebuffer per packet")
            XCTAssertEqual(adaptive.addedDelay, UInt64(adaptive.target - 8) * 10_000_000)
        }
    }

    func testFiveMinuteBurstsAndIndependentSourceClocksRemainStable() {
        for ppm in [-1_000.0, 1_000.0] {
            let result = simulate(batchMilliseconds: 260, adaptive: true,
                                  startingSequence: .max - 10,
                                  durationMilliseconds: 300_000, sourcePPM: ppm)
            XCTAssertEqual(result.concealedAfterWarmup, 0, "Source clock \(ppm) ppm")
            XCTAssertLessThan(result.maximumQueued, 64)
            XCTAssertGreaterThan(result.outputs, 29_000)
            // This is a synthetic source-timeline observation, not a measured
            // cross-device latency. The occupancy clock adds slack under bursts.
            print("adaptive 260 ms / \(ppm) ppm: target=\(result.target * 10) ms, " +
                  "maximum timeline delay=\(result.maximumTimelineDelayMilliseconds) ms, " +
                  "maximum queued=\(result.maximumQueued), adjustments=\(result.adjustments)")
        }
    }

    func testBurstAdaptationPreservesSequenceWraparound() {
        let result = simulate(batchMilliseconds: 260, adaptive: true,
                              startingSequence: .max - 10)
        XCTAssertEqual(result.concealedAfterWarmup, 0)
        XCTAssertEqual(result.adjustments, 1)
        XCTAssertGreaterThan(result.outputs, 1_900)
    }

    func testDuplicateAndAlreadyPlayedPacketsCannotRepeatedlyGrowDelay() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 4, targetPackets: 8, capacity: 64,
                                          maximumTargetPackets: 30)
        XCTAssertEqual(playout.insert(packet(100), now: 0), .accepted)
        XCTAssertFalse(try XCTUnwrap(playout.pop(now: 80_000_000)).concealed)
        for tick in 9...18 { _ = playout.pop(now: UInt64(tick) * 10_000_000) }
        for sequence: UInt32 in [100, 99, 100, 98] {
            XCTAssertEqual(playout.insert(packet(sequence), now: 180_000_000), .late)
        }
        XCTAssertEqual(playout.targetPackets, 8)
        XCTAssertEqual(playout.targetAdjustments, 0)

        XCTAssertEqual(playout.insert(packet(101), now: 180_000_000), .late)
        let grownTarget = playout.targetPackets
        XCTAssertGreaterThan(grownTarget, 8)
        for _ in 0..<20 { XCTAssertEqual(playout.insert(packet(101), now: 180_000_000), .late) }
        for sequence: UInt32 in 102...118 { _ = playout.insert(packet(sequence), now: 180_000_000) }
        XCTAssertEqual(playout.targetPackets, grownTarget)
        XCTAssertEqual(playout.targetAdjustments, 1)
        XCTAssertEqual(playout.insert(packet(118), now: 180_000_000), .duplicate)
        XCTAssertEqual(playout.targetAdjustments, 1)
    }

    func testActualPacketLossDoesNotGrowDelay() {
        let result = simulate(batchMilliseconds: 10, adaptive: true, dropEvery: 11)
        XCTAssertGreaterThan(result.concealed, 100)
        XCTAssertEqual(result.late, 0)
        XCTAssertEqual(result.target, 8)
        XCTAssertEqual(result.adjustments, 0)
    }

    func testDeliveryBeyondBudgetKeepsDelayAndStorageBounded() {
        let result = simulate(batchMilliseconds: 350, adaptive: true)
        XCTAssertEqual(result.target, 30)
        XCTAssertEqual(result.addedDelay, 220_000_000)
        XCTAssertGreaterThan(result.concealedAfterWarmup, 0,
                             "A bounded buffer must not pretend to repair arbitrary outages")
        XCTAssertLessThanOrEqual(result.maximumQueued, 64)
    }

    func testSustainedStarvationDoesNotRatchetAdaptiveDelay() {
        let result = simulate(batchMilliseconds: 500, adaptive: true)
        XCTAssertGreaterThan(result.concealedAfterWarmup, 0)
        XCTAssertEqual(result.target, 8)
        XCTAssertEqual(result.adjustments, 0)
        XCTAssertLessThanOrEqual(result.maximumQueued, 64)
    }

    func testFreshLivePolicyStartsAtLowDelayAfterPreviousStreamGrew() {
        var first = RelayLiveMediaBuffering.makePlayout(payloadBytes: 4)
        _ = first.insert(packet(0), now: 0)
        for tick in 8...26 { _ = first.pop(now: UInt64(tick) * 10_000_000) }
        _ = first.insert(packet(1), now: 260_000_000)
        XCTAssertGreaterThan(first.targetPackets, 8)
        let resumed = RelayLiveMediaBuffering.makePlayout(payloadBytes: 4)
        XCTAssertEqual(resumed.targetPackets, 8)
        XCTAssertEqual(resumed.targetAdjustments, 0)
        XCTAssertEqual(resumed.addedDelayNanoseconds, 0)
        XCTAssertEqual(resumed.queuedPackets, 0)
    }

    func testCapturePauseStillNeedsForwardProgressBeforeRecovery() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 4, targetPackets: 8, capacity: 64,
                                          maximumTargetPackets: 30)
        _ = playout.insert(packet(0), now: 0)
        XCTAssertFalse(try XCTUnwrap(playout.pop(now: 80_000_000)).concealed)
        for tick in 9...40 { XCTAssertTrue(try XCTUnwrap(playout.pop(now: UInt64(tick) * 10_000_000)).concealed) }
        XCTAssertEqual(playout.insert(packet(0), now: 400_000_000), .late)
        XCTAssertEqual(playout.insert(packet(1), now: 410_000_000), .late)
        XCTAssertEqual(playout.insert(packet(2), now: 420_000_000), .late)
        XCTAssertEqual(playout.insert(packet(3), now: 430_000_000), .resynchronized)
        XCTAssertEqual(playout.targetPackets, 8)
        XCTAssertEqual(playout.targetAdjustments, 0)
        XCTAssertNil(playout.pop(now: 509_999_999))
        let recovered = try XCTUnwrap(playout.pop(now: 510_000_000))
        XCTAssertFalse(recovered.concealed)
        XCTAssertEqual(recovered.packet.sequence, 3)
    }

    func testWorkerStallStillSkipsStaleTimelineWithoutGrowingNetworkDelay() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 4, targetPackets: 8, capacity: 64,
                                          maximumTargetPackets: 30)
        for sequence: UInt32 in 0..<8 { _ = playout.insert(packet(sequence), now: 0) }
        XCTAssertEqual(playout.pop(now: 80_000_000)?.packet.sequence, 0)
        let afterStall = try XCTUnwrap(playout.pop(now: 500_000_000))
        XCTAssertGreaterThan(afterStall.packet.sequence, 1)
        XCTAssertGreaterThan(playout.skippedDeadlines, 0)
        XCTAssertNil(playout.pop(now: 500_000_000))
        XCTAssertEqual(playout.insert(packet(1), now: 501_000_000), .late)
        XCTAssertEqual(playout.targetPackets, 8)
        XCTAssertEqual(playout.targetAdjustments, 0)
    }

    func testLiveReassemblyRetainsSplitFragmentsBeyondOldLifetime() throws {
        let streamID = UUID()
        let payload = Data((0..<3_840).map { UInt8($0 % 251) })
        let original = RelayPacket(type: .audio, sequence: 7, payload: payload)
        let fragments = try RelayMediaDatagram.encode(packet: original, streamID: streamID).map {
            try XCTUnwrap(RelayMediaDatagram.decode($0))
        }
        var assembler = RelayLiveMediaBuffering.makeReassembler(streamID: streamID, payloadBytes: payload.count)
        XCTAssertNil(assembler.accept(fragments[0], now: 0))
        assembler.expire(now: 260_000_000)
        XCTAssertEqual(assembler.pendingCount, 1, "A 120 ms expiry would defeat the longer playout budget")
        XCTAssertNil(assembler.accept(fragments[1], now: 260_000_000))
        XCTAssertNil(assembler.accept(fragments[2], now: 260_000_000))
        let reassembled = try XCTUnwrap(assembler.accept(fragments[3], now: 260_000_000))
        XCTAssertEqual(reassembled.payload, payload)
        XCTAssertEqual(reassembled.sequence, 7)
        XCTAssertEqual(assembler.expiredPackets, 0)

        // A genuinely incomplete packet still expires at the production bound.
        XCTAssertNil(assembler.accept(fragments[0], now: 300_000_000))
        assembler.expire(now: 300_000_000 + RelayLiveMediaBuffering.reassemblyLifetimeNanoseconds)
        XCTAssertEqual(assembler.pendingCount, 0)
        XCTAssertEqual(assembler.expiredPackets, 1)
    }

    func testAdaptiveDeadlineAndLargeRenderQuantumSettleAfterOneRebuffer() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let framesPerPacket = 48 // Scaled 4.8 kHz, still exactly 10 ms per packet.
        let payload = [Float](repeating: 0.5, count: framesPerPacket).withUnsafeBytes { Data($0) }
        var playout = RelayDeadlinePlayout(payloadBytes: payload.count, targetPackets: 8, capacity: 64,
                                          correctClockDrift: true, maximumTargetPackets: 30)
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: framesPerPacket,
                                     maximumPackets: 24, correctClockDrift: true)
        let output = UnsafeMutablePointer<Float>.allocate(capacity: 410)
        defer { output.deallocate() }
        var nextPacket = 0
        var nextRender = 0.0
        var overflows = 0
        var warmupUnderruns: UInt64 = 0
        for milliseconds in 0...20_000 {
            let now = UInt64(milliseconds) * 1_000_000
            if milliseconds % 260 == 0 {
                while nextPacket <= milliseconds / 10 {
                    _ = playout.insert(RelayPacket(type: .audio, sequence: UInt32(nextPacket), payload: payload), now: now)
                    nextPacket += 1
                }
            }
            if milliseconds % 5 == 0 {
                while let packet = playout.pop(now: now) {
                    if milliseconds > 1_000 { XCTAssertFalse(packet.concealed) }
                    if !ring.write(packet.packet.payload) { overflows += 1 }
                }
            }
            if Double(milliseconds) >= nextRender {
                _ = ring.render(frameCount: 410, left: output)
                // Independent hardware clock, 500 ppm faster than the producer.
                nextRender += 410.0 / 4_800 * 1_000 / 1.0005
            }
            if milliseconds == 1_000 { warmupUnderruns = ring.snapshot().underruns }
        }
        XCTAssertEqual(overflows, 0)
        XCTAssertEqual(ring.snapshot().underruns, warmupUnderruns,
                       "Once the network target settles, render playback must stay supplied")
        XCTAssertEqual(playout.targetAdjustments, 1)
        XCTAssertLessThanOrEqual(abs(ring.snapshot().correctionPPM), 2_000)
    }
}
