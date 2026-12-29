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

    /// Same service schedule as the legacy test. Grants travel instantly
    /// backwards. PCM and probe echoes compete for the same forward FIFO.
    private func recover(slowdown: Bool, priority: RelayPlaybackPriority = .continuity) throws -> (peak: Int, final: Int, resets: Int, heard: Int) {
        var receiver = RelayMediaFreshness(priority: priority)
        var sender = RelayCaptureGrants()
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 4, reclaimDelay: true, priority: priority)
        enum Transit { case pcm(RelayPacket), echo(RelayMediaGrant) }
        var fifo: [Transit] = []
        var nextDelivery = 0, resets = 0, heard = 0, peak = 0, final = 0
        var total = 0, worstGap = 0, lastOutputTime = 0
        var lastSequence: UInt32?
        for ms in stride(from: 0, through: 30_000, by: 5) {
            let now = UInt64(ms) * 1_000_000
            if receiver.beginRecoveryIfNeeded(now: now) {
                resets += 1
                playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 4, reclaimDelay: true, priority: priority)
            }
            if let grant = receiver.issueIfDue(now: now) {
                sender.receive(grant, now: now)
                if grant.probe { fifo.append(.echo(grant)) }
            }
            if ms.isMultiple(of: 10), let stamp = sender.stamp(capturedAt: now, now: now) {
                var packet = RelayPacket(type: .audio, sequence: UInt32(ms / 10), payload: Data(count: 4))
                packet.mediaGrantID = stamp
                fifo.append(.pcm(packet))
            }
            if ms == nextDelivery {
                nextDelivery += slowdown && (3_000..<18_000).contains(ms) ? 15 : 10
                if !fifo.isEmpty {
                    switch fifo.removeFirst() {
                    case .pcm(let packet):
                        if let age = receiver.age(of: packet.mediaGrantID, now: now) {
                            receiver.assembled(now: now, grantAge: age)
                            _ = playout.insert(packet, now: now)
                        } else {
                            receiver.rejectedFragment(now: now)
                        }
                    case .echo(let grant):
                        _ = receiver.acceptEcho(grant, now: now)
                    }
                }
            }
            for _ in 0..<4 {
                guard let output = playout.pop(now: now) else { break }
                guard !output.concealed,
                      let bound = receiver.checkOutput(id: output.packet.mediaGrantID, now: now) else { continue }
                let sequence = output.packet.sequence
                if let lastSequence { XCTAssertGreaterThan(sequence, lastSequence) }
                lastSequence = sequence
                final = ms - Int(sequence) * 10
                XCTAssertGreaterThanOrEqual(final, 0)
                XCTAssertLessThanOrEqual(final, Int(bound / 1_000_000))
                total += 1
                worstGap = max(worstGap, ms - lastOutputTime)
                lastOutputTime = ms
                peak = max(peak, final)
                if ms >= 20_000 { heard += 1 }
            }
        }
        print("recovery experiment \(priority.rawValue) slow=\(slowdown) peak=\(peak) final=\(final) resets=\(resets) last10s=\(heard) delivered=\(total) gap=\(worstGap)")
        return (peak, final, resets, heard)
    }

    func testFreshnessAndRecoveryOnIdenticalForwardFIFO() throws {
        let steady = try recover(slowdown: false)
        XCTAssertEqual(steady.peak, 80)
        XCTAssertEqual(steady.resets, 0)
        let slowed = try recover(slowdown: true)
        XCTAssertGreaterThan(slowed.resets, 0)
        XCTAssertLessThanOrEqual(slowed.peak, 400)
        XCTAssertLessThanOrEqual(slowed.final, 100)
        XCTAssertGreaterThanOrEqual(slowed.heard, 995)
    }

    func testVideoPriorityDrainsTheSameFIFOAndReturnsToLiveAudio() throws {
        let steady = try recover(slowdown: false, priority: .video)
        XCTAssertEqual(steady.peak, 30)
        XCTAssertEqual(steady.resets, 0)
        let slowed = try recover(slowdown: true, priority: .video)
        XCTAssertGreaterThan(slowed.resets, 0)
        XCTAssertLessThanOrEqual(slowed.peak, 400)
        XCTAssertLessThanOrEqual(slowed.final, 100)
        XCTAssertGreaterThanOrEqual(slowed.heard, 995)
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
