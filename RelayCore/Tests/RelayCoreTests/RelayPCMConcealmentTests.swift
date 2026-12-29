import Foundation
import XCTest
@testable import RelayCore

final class RelayPCMConcealmentTests: XCTestCase {
    private func slot(_ format: RelayAudioFormat, _ sequence: UInt32, partial: Int = 0,
                      sample: ((Int, Int) -> Float)? = nil) -> RelayDeadlinePlayout.Output {
        let count = Int(format.framesPerPacket)
        let channels = Int(format.channelCount)
        let pcm = (0..<(count * channels)).map { sample?($0 / channels, $0 % channels) ?? 0 }
        let packet = RelayPacket(type: .audio, sequence: sequence, payload: pcm.withUnsafeBytes { Data($0) })
        return .init(packet: packet, concealed: sample == nil || partial > 0, retainedPartialFrames: partial)
    }

    private func samples(_ output: RelayDeadlinePlayout.Output) -> [Float] {
        var values = Array(repeating: Float.zero, count: output.packet.payload.count / 4)
        _ = values.withUnsafeMutableBytes { output.packet.payload.copyBytes(to: $0) }
        return values
    }

    func testPeriodicInputUsesOneStereoPeriodAndStopsAtThirtyMilliseconds() {
        for format in RelayAudioFormat.standardCapabilities {
            var plc = RelayPCMConcealment(format: format)
            let frames = Int(format.framesPerPacket)
            let channels = Int(format.channelCount)
            func tone(_ i: Int, _ c: Int) -> Float {
                Float(0.5 * sin(4 * Double.pi * Double(i) / Double(frames))) * (c == 0 ? 1 : -1)
            }
            for seq in [UInt32.max - 1, UInt32.max] {
                let original = slot(format, seq, sample: tone)
                XCTAssertEqual(plc.process(original).0.packet.payload, original.packet.payload)
            }
            for seq: UInt32 in 0...2 {
                let (fill, kind) = plc.process(slot(format, seq))
                let pcm = samples(fill)
                XCTAssertTrue(fill.concealed)
                XCTAssertEqual(fill.retainedPartialFrames, 0)
                XCTAssertEqual(fill.packet.sequence, seq)
                XCTAssertEqual(kind, .continuation)
                XCTAssertTrue(pcm.allSatisfy { $0.isFinite && abs($0) <= 0.501 })
                if channels == 2 {
                    for frame in 0..<frames { XCTAssertEqual(pcm[frame * 2], -pcm[frame * 2 + 1]) }
                }
                if seq == 0 {
                    let error = (0..<frames).map { abs(pcm[$0 * channels] - tone($0, 0)) }
                    XCTAssertLessThan(error.reduce(0, +) / Float(frames), 0.06)
                }
                if seq == 2 { XCTAssertEqual(pcm.last, 0) }
            }
            let (empty, kind) = plc.process(slot(format, 3))
            XCTAssertEqual(kind, .empty)
            XCTAssertTrue(samples(empty).allSatisfy { $0 == 0 })
            let incoming = slot(format, 4, sample: tone)
            XCTAssertEqual(plc.process(incoming).0.packet.payload, incoming.packet.payload)
            XCTAssertEqual(plc.process(slot(format, 5)).1, .fade)
        }
    }

    func testNoContinuationAfterResetSkipPartialSilenceOrNonfiniteData() {
        let format = RelayAudioFormat.standardCapabilities[1]
        var plc = RelayPCMConcealment(format: format)
        func prime(_ value: Float) {
            for seq: UInt32 in 1...2 { _ = plc.process(slot(format, seq) { _, _ in value }) }
        }
        prime(0.2)
        plc.reset()
        XCTAssertEqual(plc.process(slot(format, 3)).1, .empty)
        prime(0.2)
        XCTAssertEqual(plc.process(slot(format, 4)).1, .empty)
        prime(0.2)
        let partial = slot(format, 3, partial: 240) { i, _ in i < 240 ? 0.1 : 0 }
        XCTAssertEqual(plc.process(partial).0.packet.payload, partial.packet.payload)
        XCTAssertEqual(plc.process(slot(format, 4)).1, .empty)
        for value: Float in [0, .nan, .infinity, 2] {
            prime(value)
            XCTAssertEqual(plc.process(slot(format, 3)).1, .empty)
        }
    }

    func testSameRenderTimingAndLowerErrorDuringDeliveryBursts() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let format = RelayAudioFormat.standardCapabilities[1]
        var plc = RelayPCMConcealment(format: format)
        let old = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video)
        let new = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video, recoverLateTails: true)
        let ideal = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video)
        var clock = RelayDeadlinePlayout(payloadBytes: 3840, targetPackets: 10, capacity: 64,
                                        correctClockDrift: true, maximumTargetPackets: 10)
        let source = (0...400).map { seq in
            slot(format, UInt32(seq)) { frame, ch in
                let phase = 2 * Double.pi * 233 * Double(seq * 480 + frame) / 48_000
                return Float(0.4 * sin(phase) + 0.1 * sin(phase * 2)) * (ch == 0 ? 1 : -1)
            }
        }
        var before = [Float](repeating: 0, count: 240), after = before, reference = before
        var next = 0, predictions = 0, misses = 0
        var originalError: Double = 0, adjustedError: Double = 0
        for ms in stride(from: 0, through: 4_000, by: 5) {
            let now = UInt64(ms) * 1_000_000
            let hold = [110, 120, 125, 130, 140, 150, 170, 230][ms / 500 % 8]
            if !(200..<(200 + hold)).contains(ms % 500) {
                while next <= ms / 10 {
                    let packet = source[next].packet
                    if clock.insert(packet, now: now) == .late {
                        _ = old.offerRepair(packet)
                        _ = new.offerRepair(packet)
                    }
                    next += 1
                }
            }
            while let out = clock.pop(now: now) {
                if out.concealed { misses += 1 }
                let (adjusted, kind) = plc.process(out)
                if kind == .continuation { predictions += 1 }
                XCTAssertEqual(out.packet.sequence, adjusted.packet.sequence)
                XCTAssertEqual(out.concealed, adjusted.concealed)
                XCTAssertTrue(old.write(out))
                XCTAssertTrue(new.write(adjusted))
                XCTAssertTrue(ideal.write(source[Int(out.packet.sequence)]))
            }
            let n = old.render(frameCount: 240, left: &before)
            XCTAssertEqual(new.render(frameCount: 240, left: &after), n)
            XCTAssertEqual(ideal.render(frameCount: 240, left: &reference), n)
            let a = old.snapshot(), b = new.snapshot()
            XCTAssertEqual(a.consumedFrames, b.consumedFrames)
            XCTAssertEqual(a.queuedFrames, b.queuedFrames)
            XCTAssertEqual(a.correctionPPM, b.correctionPPM)
            if before == reference { XCTAssertEqual(after, reference) }
            for i in 0..<n {
                originalError += abs(Double(before[i] - reference[i]))
                adjustedError += abs(Double(after[i] - reference[i]))
            }
        }
        XCTAssertGreaterThan(predictions, 0)
        XCTAssertGreaterThan(new.repairedTailFrames, 0)
        XCTAssertEqual(old.firstPrimeFrames, new.firstPrimeFrames)
        XCTAssertEqual(old.repairedWholePackets, new.repairedWholePackets)
        XCTAssertEqual(new.snapshot().underruns, 0)
        XCTAssertLessThan(adjustedError, originalError)
        print("Fixed burst replay, misses", misses, "continuations", predictions,
              "tail frames", new.repairedTailFrames, "absolute error", originalError, adjustedError)
    }

    func testMeasureFirstMissingSlotCostSeparatelyFromRingPublication() {
        let format = RelayAudioFormat.standardCapabilities[1]
        let first = slot(format, 0) { i, _ in Float(sin(Double(i) * .pi / 120)) * 0.4 }
        let second = slot(format, 1) { i, _ in Float(sin(Double(i) * .pi / 120)) * 0.4 }
        let gap = slot(format, 2)
        var plc = RelayPCMConcealment(format: format)
        var costs: [UInt64] = []
        for _ in 0..<100 {
            _ = plc.process(first)
            _ = plc.process(second)
            let begin = DispatchTime.now().uptimeNanoseconds
            let result = plc.process(gap)
            costs.append(DispatchTime.now().uptimeNanoseconds - begin)
            XCTAssertEqual(result.1, .continuation)
            XCTAssertEqual(result.0.packet.payload.count, format.maximumPayloadBytes)
        }
        costs.sort()
        print("First missing slot ns across 100 trials, median", costs[49], "p95", costs[94], "max", costs[99])
    }

    func testUncorrelatedNoiseOnlyFadesTheBoundary() {
        let format = RelayAudioFormat.standardCapabilities[0]
        var plc = RelayPCMConcealment(format: format)
        var state: UInt32 = 7
        for seq: UInt32 in 0...1 {
            _ = plc.process(slot(format, seq) { _, _ in
                state = state &* 1_664_525 &+ 1_013_904_223
                return Float(state % 1000) / 1000 - 0.5
            })
        }
        let (fill, kind) = plc.process(slot(format, 2))
        XCTAssertEqual(kind, .fade)
        XCTAssertTrue(samples(fill).dropFirst(48).allSatisfy { $0 == 0 })
        XCTAssertEqual(plc.process(slot(format, 3)).1, .empty)
    }
}
