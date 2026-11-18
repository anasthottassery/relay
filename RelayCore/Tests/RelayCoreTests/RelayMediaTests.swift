import XCTest
@testable import RelayCore

final class RelayMediaTests: XCTestCase {
    let stream = UUID()
    func packet(_ sequence: UInt32, bytes: Int = 3840) -> RelayPacket {
        RelayPacket(type: .audio, sequence: sequence, payload: Data((0..<bytes).map { UInt8($0 % 251) }))
    }
    func testFragmentReorderingDuplicateAndExactReassembly() throws {
        let original = packet(42)
        let fragments = RelayMediaDatagram.encode(packet: original, streamID: stream)
        XCTAssertEqual(fragments.count, 4)
        XCTAssertTrue(fragments.allSatisfy { $0.count == 992 })
        var assembler = RelayMediaReassembler(streamID: stream, payloadBytes: 3840)
        for index in [2, 2, 0, 3] {
            XCTAssertNil(assembler.accept(try XCTUnwrap(RelayMediaDatagram.decode(fragments[index])), now: 1))
        }
        let complete = assembler.accept(try XCTUnwrap(RelayMediaDatagram.decode(fragments[1])), now: 2)
        XCTAssertEqual(complete?.payload, original.payload)
        XCTAssertEqual(complete?.sequence, 42)
        XCTAssertEqual(assembler.pendingCount, 0)
    }
    func testMalformedAndWrongStreamAreRejected() throws {
        let valid = RelayMediaDatagram.encode(packet: packet(0), streamID: stream)[0]
        for offset in [0, 4, 5, 6, 7, 28, 30] {
            var bad = valid; bad[offset] = 255
            XCTAssertNil(RelayMediaDatagram.decode(bad))
        }
        XCTAssertNil(RelayMediaDatagram.decode(valid.dropLast()))
        var assembler = RelayMediaReassembler(streamID: UUID(), payloadBytes: 3840)
        XCTAssertNil(assembler.accept(try XCTUnwrap(RelayMediaDatagram.decode(valid)), now: 0))
        XCTAssertEqual(assembler.pendingCount, 0)
    }
    func testMissingFragmentsExpireAndStorageIsBounded() throws {
        var assembler = RelayMediaReassembler(streamID: stream, payloadBytes: 3840, capacity: 2, lifetimeNanoseconds: 10)
        for seq: UInt32 in 0..<3 {
            let fragment = try XCTUnwrap(RelayMediaDatagram.decode(RelayMediaDatagram.encode(packet: packet(seq), streamID: stream)[0]))
            _ = assembler.accept(fragment, now: UInt64(seq))
        }
        XCTAssertEqual(assembler.pendingCount, 2)
        XCTAssertEqual(assembler.expiredPackets, 1)
        assembler.expire(now: 12)
        XCTAssertEqual(assembler.pendingCount, 0)
        XCTAssertEqual(assembler.expiredPackets, 3)
    }
    func testPlayoutReordersConcealsAndRejectsLatePackets() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 8, targetPackets: 2, capacity: 8)
        XCTAssertEqual(playout.insert(packet(0, bytes: 8), now: 0), .accepted)
        XCTAssertEqual(playout.insert(packet(2, bytes: 8), now: 1), .accepted)
        XCTAssertNil(playout.pop(now: 19_999_999))
        XCTAssertEqual(playout.pop(now: 20_000_000)?.packet.sequence, 0)
        let missing = try XCTUnwrap(playout.pop(now: 30_000_000))
        XCTAssertTrue(missing.concealed)
        XCTAssertEqual(missing.packet.payload, Data(repeating: 0, count: 8))
        XCTAssertEqual(playout.insert(packet(1, bytes: 8), now: 31_000_000), .late)
        XCTAssertEqual(playout.pop(now: 40_000_000)?.packet.sequence, 2)
    }
    func testClockStallDoesNotEmitCatchUpBurstAndWraparoundWorks() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 8, targetPackets: 1, capacity: 8)
        _ = playout.insert(packet(.max, bytes: 8), now: 0)
        _ = playout.insert(packet(0, bytes: 8), now: 1)
        XCTAssertEqual(playout.pop(now: 10_000_000)?.packet.sequence, .max)
        XCTAssertEqual(playout.pop(now: 20_000_000)?.packet.sequence, 0)
        XCTAssertNotNil(playout.pop(now: 500_000_000))
        XCTAssertNil(playout.pop(now: 500_000_000))
        XCTAssertGreaterThan(playout.skippedDeadlines, 0)
        XCTAssertLessThanOrEqual(playout.queuedPackets, playout.capacity)
    }
    func testLongDeterministicStreamAndRecoveryRemainBounded() {
        var playout = RelayDeadlinePlayout(payloadBytes: 8)
        for seq: UInt32 in 0..<100_000 {
            let now = UInt64(seq) * 10_000_000
            if seq % 97 != 0 { _ = playout.insert(packet(seq, bytes: 8), now: now) }
            _ = playout.pop(now: now)
            XCTAssertLessThanOrEqual(playout.queuedPackets, playout.capacity)
        }
        XCTAssertEqual(playout.insert(packet(200_000, bytes: 8), now: 2_000_000_000_000), .resynchronized)
        XCTAssertEqual(playout.queuedPackets, 1)
    }

    func testCapturePauseRecoversWithoutReplayingPreviouslyPlayedAudio() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 8, targetPackets: 2, capacity: 8)
        _ = playout.insert(packet(0, bytes: 8), now: 0)
        XCTAssertFalse(try XCTUnwrap(playout.pop(now: 20_000_000)).concealed)
        // Capture stops producing sequences; the receiver keeps its clock moving.
        for tick in 3...50 { XCTAssertTrue(try XCTUnwrap(playout.pop(now: UInt64(tick) * 10_000_000)).concealed) }
        XCTAssertEqual(playout.insert(packet(0, bytes: 8), now: 500_000_000), .late)
        XCTAssertEqual(playout.insert(packet(1, bytes: 8), now: 510_000_000), .late)
        XCTAssertEqual(playout.insert(packet(2, bytes: 8), now: 520_000_000), .late)
        XCTAssertEqual(playout.insert(packet(3, bytes: 8), now: 530_000_000), .resynchronized)
        XCTAssertNil(playout.pop(now: 549_999_999))
        let recovered = try XCTUnwrap(playout.pop(now: 550_000_000))
        XCTAssertFalse(recovered.concealed)
        XCTAssertEqual(recovered.packet.sequence, 3)
        XCTAssertEqual(recovered.packet.payload, packet(3, bytes: 8).payload)
    }

    func testStaleBurstAndDuplicatesCannotImmediatelyReanchorStarvedClock() throws {
        var playout = RelayDeadlinePlayout(payloadBytes: 8, targetPackets: 2, capacity: 8)
        _ = playout.insert(packet(100, bytes: 8), now: 0)
        _ = playout.pop(now: 20_000_000)
        for tick in 3...50 { _ = playout.pop(now: UInt64(tick) * 10_000_000) }
        for sequence: UInt32 in 90...100 {
            XCTAssertEqual(playout.insert(packet(sequence, bytes: 8), now: 510_000_000), .late)
        }
        // A burst cannot establish ongoing source progress merely by packet count.
        for sequence: UInt32 in 101...120 {
            XCTAssertEqual(playout.insert(packet(sequence, bytes: 8), now: 510_000_000), .late)
        }
        XCTAssertEqual(playout.insert(packet(120, bytes: 8), now: 540_000_000), .late)
        XCTAssertEqual(playout.insert(packet(119, bytes: 8), now: 550_000_000), .late)
        XCTAssertEqual(playout.queuedPackets, 0)
        XCTAssertEqual(playout.insert(packet(121, bytes: 8), now: 560_000_000), .resynchronized)
        XCTAssertEqual(playout.queuedPackets, 1)
    }

    func testCapturePauseRecoveryAcrossSequenceWraparound() {
        var playout = RelayDeadlinePlayout(payloadBytes: 8, targetPackets: 2, capacity: 8)
        _ = playout.insert(packet(.max, bytes: 8), now: 0)
        _ = playout.pop(now: 20_000_000)
        for tick in 3...20 { _ = playout.pop(now: UInt64(tick) * 10_000_000) }
        XCTAssertEqual(playout.insert(packet(.max, bytes: 8), now: 210_000_000), .late)
        XCTAssertEqual(playout.insert(packet(0, bytes: 8), now: 220_000_000), .late)
        XCTAssertEqual(playout.insert(packet(1, bytes: 8), now: 230_000_000), .late)
        XCTAssertEqual(playout.insert(packet(2, bytes: 8), now: 240_000_000), .resynchronized)
        XCTAssertEqual(playout.pop(now: 260_000_000)?.packet.sequence, 2)
    }
}
