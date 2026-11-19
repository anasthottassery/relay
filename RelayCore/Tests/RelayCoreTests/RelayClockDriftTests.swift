import XCTest
@testable import RelayCore

final class RelayClockDriftTests: XCTestCase {
    func testCoupledClocksWithLargeHardwareQuantumStayBounded() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        for sourcePPM in [-1000.0, 1000.0] {
            var playout = RelayDeadlinePlayout(payloadBytes: 48 * 4, correctClockDrift: true)
            let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 48,
                                         maximumPackets: 24, correctClockDrift: true)
            let payload = [Float](repeating: 0.5, count: 48).withUnsafeBytes { Data($0) }
            let output = UnsafeMutablePointer<Float>.allocate(capacity: 410)
            defer { output.deallocate() }
            var nextSource = 0.0, nextRender = 0.0
            var sequence: UInt32 = 0
            var concealed = 0, overflow = 0
            for tick in 0..<300_000 {
                let time = Double(tick) / 1000
                let now = UInt64(tick) * 1_000_000
                while nextSource <= time {
                    _ = playout.insert(RelayPacket(type: .audio, sequence: sequence, payload: payload), now: now)
                    sequence &+= 1
                    nextSource += 0.01 / (1 + sourcePPM / 1_000_000)
                }
                if tick % 5 == 0 {
                    while let packet = playout.pop(now: now) {
                        if packet.concealed { concealed += 1 }
                        if !ring.write(packet.packet.payload) { overflow += 1 }
                    }
                }
                if time >= nextRender {
                    _ = ring.render(frameCount: 410, left: output)
                    nextRender += (410.0 / 4800) / (1 + 500.0 / 1_000_000)
                }
            }
            XCTAssertEqual(concealed, 0)
            XCTAssertEqual(overflow, 0)
            XCTAssertEqual(ring.snapshot().underruns, 0)
        }
    }

    func testResamplerPreservesToneAmplitudeAndStereoPhaseAcrossWraps() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        for frequency in [1000.0, 10_000.0, 18_000.0] {
            let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, correctClockDrift: true)
            let left = UnsafeMutablePointer<Float>.allocate(capacity: 480)
            let right = UnsafeMutablePointer<Float>.allocate(capacity: 480)
            defer { left.deallocate(); right.deallocate() }
            var generated = 0, measured = 0
            var energy = 0.0
            for cycle in 0..<120 {
                while ring.snapshot().queuedFrames < 2400 {
                    let data = (generated..<(generated + 480)).flatMap { frame -> [Float] in
                        let sample = Float(sin(2 * Double.pi * frequency * Double(frame) / 48_000))
                        return [sample, -sample]
                    }.withUnsafeBytes { Data($0) }
                    XCTAssertTrue(ring.write(data))
                    generated += 480
                }
                XCTAssertEqual(ring.render(frameCount: 480, left: left, right: right), 480)
                for frame in 0..<480 {
                    XCTAssertEqual(left[frame], -right[frame], accuracy: 0.00001)
                    if cycle > 5 { energy += Double(left[frame] * left[frame]); measured += 1 }
                }
            }
            XCTAssertEqual(sqrt(energy / Double(measured)), sqrt(0.5), accuracy: 0.015)
            XCTAssertEqual(ring.snapshot().underruns, 0)
        }
    }

    func testControllerBoundsSlewAndRejectsInvalidObservations() {
        var clock = RelayClockDiscipline()
        XCTAssertEqual(clock.update(errorPackets: 100, elapsedSeconds: 0.01), 2.5)
        XCTAssertEqual(clock.update(errorPackets: .nan, elapsedSeconds: 1), 2.5)
        for _ in 0..<4000 { clock.update(errorPackets: 100, elapsedSeconds: 0.01) }
        XCTAssertEqual(clock.correctionPPM, 2000)
        for _ in 0..<6000 { clock.update(errorPackets: -100, elapsedSeconds: 0.01) }
        XCTAssertEqual(clock.correctionPPM, -2000)
        clock.reset()
        XCTAssertEqual(clock.correctionPPM, 0)
    }

    func testTwentyMinuteSourceClockMismatchStaysWithinDeadlineWindow() {
        for ppm in [-1000.0, 1000.0] {
            var playout = RelayDeadlinePlayout(payloadBytes: 4, correctClockDrift: true)
            let interval = 10_000_000 / (1 + ppm / 1_000_000)
            var sequence: UInt32 = UInt32.max - 100
            var nextArrival: Double = 0
            var concealed = 0, resynchronized = 0, outputs = 0
            for tick in 0..<1_200_000 {
                let now = UInt64(tick) * 1_000_000
                while nextArrival <= Double(now) {
                    let result = playout.insert(RelayPacket(type: .audio, sequence: sequence, payload: Data([1,2,3,4])), now: now)
                    if result == .resynchronized { resynchronized += 1 }
                    sequence &+= 1
                    nextArrival += interval
                }
                if let output = playout.pop(now: now) {
                    outputs += 1
                    if output.concealed { concealed += 1 }
                }
                XCTAssertLessThanOrEqual(playout.queuedPackets, 32)
            }
            XCTAssertGreaterThan(outputs, 119_000)
            XCTAssertEqual(concealed, 0, "source ppm \(ppm)")
            XCTAssertEqual(resynchronized, 0)
            XCTAssertEqual(playout.clockCorrectionPPM, ppm, accuracy: 800)
        }
    }

    func testBurstJitterDoesNotCauseUnboundedCorrectionOrReplayAfterStall() {
        var playout = RelayDeadlinePlayout(payloadBytes: 1, correctClockDrift: true)
        var last: UInt32?
        for tick in 0..<30_000 {
            let now = UInt64(tick) * 1_000_000
            if tick % 30 == 0 {
                for sequence in (tick / 10)..<(tick / 10 + 3) {
                    _ = playout.insert(RelayPacket(type: .audio, sequence: UInt32(sequence), payload: Data([1])), now: now)
                }
            }
            if let output = playout.pop(now: now) {
                XCTAssertFalse(output.concealed)
                if let last { XCTAssertEqual(output.packet.sequence, last &+ 1) }
                last = output.packet.sequence
            }
            XCTAssertLessThanOrEqual(abs(playout.clockCorrectionPPM), 2000)
        }
        let afterStall = playout.pop(now: 31_000_000_000)
        XCTAssertNotNil(afterStall)
        XCTAssertEqual(playout.clockCorrectionPPM, 0)
    }

    func testResamplerTracksBothClockDirectionsAndPreservesStereoDC() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        // Ten-millisecond packets at a scaled 4.8 kHz test rate keep the long
        // simulation cheap; production uses the same packet-domain controller.
        for ppm in [-1000.0, 1000.0] {
            let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 48, correctClockDrift: true)
            let payload = (0..<48).flatMap { _ in [Float(0.25), Float(-0.5)] }.withUnsafeBytes { Data($0) }
            let left = UnsafeMutablePointer<Float>.allocate(capacity: 96)
            let right = UnsafeMutablePointer<Float>.allocate(capacity: 96)
            defer { left.deallocate(); right.deallocate() }
            var nextArrival = 0.0
            var overflow = 0
            for cycle in 0..<15_000 { // five minutes, separate producer and hardware clocks
                let now = Double(cycle) * 0.02
                while nextArrival <= now {
                    if !ring.write(payload) { overflow += 1 }
                    nextArrival += 0.01 / (1 + ppm / 1_000_000)
                }
                let count = ring.render(frameCount: 96, left: left, right: right)
                if cycle > 10 { XCTAssertEqual(count, 96) }
                if count > 0 {
                    XCTAssertEqual(left[count - 1], 0.25, accuracy: 0.00001)
                    XCTAssertEqual(right[count - 1], -0.5, accuracy: 0.00001)
                }
            }
            XCTAssertEqual(overflow, 0)
            XCTAssertEqual(ring.snapshot().underruns, 0)
            XCTAssertEqual(Double(ring.snapshot().correctionPPM), ppm, accuracy: 800)
        }
    }
}
