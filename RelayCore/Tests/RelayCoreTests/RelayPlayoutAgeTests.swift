import Foundation
import XCTest
@testable import RelayCore

/// A diagnostic with one virtual clock. The fixture knows when each packet
/// was produced. The V1 receiver itself does not get that timestamp.
final class RelayPlayoutAgeTests: XCTestCase {
    private enum Delivery: String {
        case regular, freshestAvailable, queuedInOrder
    }

    private struct Result {
        var arrivals = 0
        var outputs = 0
        var concealed = 0
        var resets = 0
        var peakQueued = 0
        var peakArrivalAgeMS = 0
        var peakOutputAgeMS = 0
        var finalOutputAgeMS: Int?
    }

    private func measure(_ delivery: Delivery) -> Result {
        let format = RelayAudioFormat(sampleRateHz: 48_000, channelCount: 2,
                                      channelLayout: .stereoLeftRight, framesPerPacket: 480)
        let payload = Data(repeating: 1, count: format.maximumPayloadBytes)
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: payload.count)
        let assembler = RelayLiveMediaBuffering.makeReassembler(streamID: UUID(), payloadBytes: payload.count)
        var result = Result()
        var nextArrival = 0
        var lastAudible: UInt32?

        for ms in stride(from: 0, through: 30_000, by: 5) {
            let now = UInt64(ms) * 1_000_000
            if ms == nextArrival {
                // Source produces one packet every 10 ms throughout. At each
                // delivery, take either the newest packet or the oldest unsent.
                let sequence = delivery == .queuedInOrder ? result.arrivals : ms / 10
                let packet = RelayPacket(type: .audio, sequence: UInt32(sequence), payload: payload)
                if playout.insert(packet, now: now) == .resynchronized { result.resets += 1 }
                result.arrivals += 1
                result.peakArrivalAgeMS = max(result.peakArrivalAgeMS, ms - sequence * 10)
                let slow = delivery != .regular && (3_000..<18_000).contains(ms)
                nextArrival += slow ? 15 : 10
            }
            result.peakQueued = max(result.peakQueued, playout.queuedPackets)
            for _ in 0..<4 {
                guard let output = playout.pop(now: now, reassembler: assembler, format: format) else { break }
                result.outputs += 1
                if output.concealed {
                    result.concealed += 1
                    continue
                }
                let sequence = output.packet.sequence
                if let lastAudible { XCTAssertGreaterThan(sequence, lastAudible) }
                lastAudible = sequence
                let age = ms - Int(sequence) * 10
                XCTAssertGreaterThanOrEqual(age, 0)
                result.peakOutputAgeMS = max(result.peakOutputAgeMS, age)
                result.finalOutputAgeMS = age
            }
        }
        XCTAssertLessThanOrEqual(result.peakQueued, playout.capacity)
        XCTAssertLessThanOrEqual(playout.targetPackets, playout.maximumTargetPackets)
        print("playout age \(delivery.rawValue) | \(result) | final target ms \(playout.targetPackets * 10)")
        return result
    }

    func testIdenticalArrivalSchedulesCanCarryDifferentAudioAges() {
        let regular = measure(.regular)
        let fresh = measure(.freshestAvailable)
        let queued = measure(.queuedInOrder)
        XCTAssertEqual(regular.arrivals, 3_001)
        XCTAssertEqual(regular.concealed, 0)
        XCTAssertEqual(regular.resets, 0)
        XCTAssertEqual(fresh.arrivals, 2_501)
        XCTAssertEqual(queued.arrivals, fresh.arrivals)
        XCTAssertEqual(fresh.peakArrivalAgeMS, 5)
        XCTAssertEqual(queued.peakArrivalAgeMS, 5_000)
        XCTAssertNotNil(regular.finalOutputAgeMS)
        XCTAssertNotNil(fresh.finalOutputAgeMS)
        // Never make playing stale audio a success condition. A future
        // receiver may intentionally suppress old packets pending fresh data.
        // Track actual output age alongside silence and resets in the log.
    }
}
