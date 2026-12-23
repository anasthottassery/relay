import XCTest
@testable import RelayCore

final class RelayDelayRecoveryTests: XCTestCase {
    private struct Result {
        var peak = 0
        var final = 0
        var catchUp = 0
        var missing = 0
        var underflows = 0
        var overflows = 0
        var finalQueue = 0
    }

    /// One 260 ms hold at 1 s. For the repeated-burst case keep batching
    /// everything after it. Scale to 4.8 kHz while keeping 10 ms packets.
    private func simulate(reclaim: Bool, repeated: Bool, quantum: Int = 48) throws -> Result {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        let payload = [Float](repeating: 0.5, count: 48).withUnsafeBytes { Data($0) }
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: payload.count, reclaimDelay: reclaim)
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 48,
                                      maximumPackets: 24, correctClockDrift: true)
        var output = [Float](repeating: 0, count: quantum)
        var nextRender = 0.0
        var nextPacket = 0
        var last: UInt32?
        var result = Result()
        var warmupUnderflows: UInt64 = 0
        for ms in 0...60_000 {
            let now = UInt64(ms) * 1_000_000
            if ms < 1_000 || (ms >= 1_260 && (!repeated || (ms - 1_000).isMultiple(of: 260))) {
                while nextPacket <= ms / 10 {
                    _ = playout.insert(RelayPacket(type: .audio, sequence: UInt32(nextPacket), payload: payload), now: now)
                    nextPacket += 1
                }
            }
            if ms.isMultiple(of: 5) {
                while let out = playout.pop(now: now) {
                    let packet = out.packet
                    if let last { XCTAssertEqual(packet.sequence, last &+ 1) }
                    last = packet.sequence
                    if packet.isCatchingUp { result.catchUp += 1 }
                    if ms >= 3_000 && out.concealed { result.missing += 1 }
                    if !ring.write(packet.payload, catchingUp: packet.isCatchingUp) { result.overflows += 1 }
                    result.final = ms - Int(packet.sequence) * 10
                    result.peak = max(result.peak, result.final)
                }
            }
            if Double(ms) >= nextRender {
                _ = ring.render(frameCount: quantum, left: &output)
                nextRender += Double(quantum) / 4.8
            }
            if ms == 3_000 { warmupUnderflows = ring.snapshot().underruns }
        }
        result.underflows = Int(ring.snapshot().underruns - warmupUnderflows)
        result.finalQueue = ring.snapshot().queuedFrames
        print("timing experiment reclaim=\(reclaim) repeated=\(repeated) quantum=\(quantum) \(result)")
        return result
    }

    func testOneBurstDoesNotPermanentlyIncreaseDelayOrMoveItIntoRenderer() throws {
        for quantum in [48, 410] {
            let baseline = try simulate(reclaim: false, repeated: false, quantum: quantum)
            let recovered = try simulate(reclaim: true, repeated: false, quantum: quantum)
            XCTAssertGreaterThan(baseline.final, 240)
            XCTAssertGreaterThan(recovered.catchUp, 0)
            XCTAssertLessThanOrEqual(recovered.final, 100)
            XCTAssertLessThanOrEqual(recovered.finalQueue, baseline.finalQueue + 96)
            XCTAssertEqual(recovered.missing, 0)
            XCTAssertEqual(recovered.overflows, 0)
            XCTAssertEqual(recovered.underflows, 0)
        }
    }

    func testLowJitterSourceDriftInBothDirections() {
        for ppm in [-1000.0, 1000.0] {
            var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 4, reclaimDelay: true)
            let interval = 10_000_000 / (1 + ppm / 1_000_000)
            var nextArrival = 0.0
            var sequence = UInt32.max - 100
            var missing = 0
            for tick in stride(from: 0, through: 180_000, by: 5) {
                let now = UInt64(tick) * 1_000_000
                while nextArrival <= Double(now) {
                    _ = playout.insert(RelayPacket(type: .audio, sequence: sequence, payload: Data(count: 4)), now: now)
                    sequence &+= 1
                    nextArrival += interval
                }
                while let out = playout.pop(now: now) {
                    if out.concealed { missing += 1 }
                }
            }
            XCTAssertEqual(missing, 0)
            XCTAssertEqual(playout.targetPackets, 8)
            XCTAssertEqual(playout.clockCorrectionPPM, ppm, accuracy: 800)
        }
    }

    func testRepeatedBurstsKeepTheJitterAllowance() throws {
        let baseline = try simulate(reclaim: false, repeated: true)
        let result = try simulate(reclaim: true, repeated: true)
        XCTAssertLessThan(result.final, baseline.final)
        XCTAssertLessThanOrEqual(result.peak, 310)
        XCTAssertEqual(result.catchUp, 0)
        XCTAssertEqual(result.missing, 0)
        XCTAssertEqual(result.underflows, 0)
        XCTAssertEqual(result.overflows, 0)
    }
}
