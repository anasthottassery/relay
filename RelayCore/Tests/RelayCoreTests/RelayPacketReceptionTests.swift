import XCTest
@testable import RelayCore

#if DEBUG
final class RelayPacketReceptionTests: XCTestCase {
    func testOutOfOrderPartialThenLateAssembly() throws {
        var t = RelayPacketRecorder()
        t.fragment(5, index: 1, count: 2, grant: 7, eligible: true, probing: false, now: 500)
        t.output(5, concealed: true, retained: 240, expired: false, window: .ordinary, skipped: 0, now: 2_000)
        t.fragment(5, index: 1, count: 2, grant: 7, eligible: true, probing: false, now: 3_000)
        t.fragment(5, index: 0, count: 2, grant: 7, eligible: true, probing: false, now: 3_001)
        t.assembled(5, admission: .late, now: 4_001)
        let trace = t.snapshot(stopped: true)
        let row = try XCTUnwrap(trace.missedPositionsV1.first)
        XCTAssertEqual(row.arrivalOffsetsUS, [2, -2])
        XCTAssertEqual(row.assemblyOffsetUS, 3)
        XCTAssertEqual(row.assembly, .late)
        XCTAssertEqual(row.decision, .partial)
        XCTAssertEqual(row.eligibleMask, 3)
        XCTAssertFalse(trace.truncated)
        XCTAssertEqual(try JSONDecoder().decode(RelayPacketReception.self,
                                                 from: JSONEncoder().encode(trace)), trace)
    }

    func testExpiredOutputAndProbeRejectionDifferFromAbsence() {
        var t = RelayPacketRecorder()
        t.fragment(.max, index: 0, count: 1, grant: 1, eligible: true, probing: false, now: 0)
        t.assembled(.max, admission: .accepted, now: 1)
        t.output(.max, concealed: true, retained: 0, expired: true, window: .gapAfterAssembly, skipped: 0, now: 2)
        t.output(0, concealed: true, retained: 0, expired: false, window: .ordinary, skipped: 0, now: 3)
        t.fragment(0, index: 0, count: 2, grant: 1, eligible: false, probing: true, now: 4)
        t.output(1, concealed: true, retained: 0, expired: false, window: .ordinary, skipped: 0, now: 5)
        let rows = t.snapshot(stopped: true).missedPositionsV1
        XCTAssertEqual(rows.map(\.decision), [.expired, .empty, .empty])
        XCTAssertEqual(rows.first?.window, .gapAfterAssembly)
        XCTAssertEqual(rows.map(\.probingMask), [0, 1, 0])
        XCTAssertEqual(rows.map(\.eligibleMask), [1, 0, 0])
        XCTAssertEqual(rows.last?.arrivalOffsetsUS, [])
    }

    func testSkipsAreSeparateAndLargeJumpsDoNotAllocateByDistance() {
        var t = RelayPacketRecorder()
        func emit(_ sequence: UInt32, _ skipped: UInt64, _ missed: Bool = false) {
            t.output(sequence, concealed: missed, retained: 0, expired: false, window: .ordinary, skipped: skipped, now: 0)
        }
        emit(.max - 2, 0)
        emit(2, 4)
        emit(2, 0, true)
        let rows = t.snapshot(stopped: false).missedPositionsV1
        XCTAssertEqual(rows.map(\.sequence), [.max - 1, .max, 0, 1, 2])
        XCTAssertTrue(rows.dropLast().allSatisfy { $0.decision == .skipped })
        XCTAssertEqual(rows.last?.ambiguous, true)
        emit(1_000_000, 999_997)
        XCTAssertTrue(t.snapshot(stopped: true).truncated)
    }
}
#endif
