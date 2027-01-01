import XCTest
@testable import RelayCore

#if DEBUG
final class RelayPacketDispatchTests: XCTestCase {
    func testOverloadAndExpiryBelongToTheDiscardedSequence() throws {
        var queue = RelayMediaSendQueue(capacity: 2, maximumInFlight: 1, maximumPendingAgeNanoseconds: 10)
        queue.dispatchTrace = RelayPacketDispatch()
        let packets = (0..<4).map { RelayPacket(type: .audio, sequence: UInt32($0),
                                                payload: $0 == 3 ? Data() : Data([1])) }
        XCTAssertEqual(queue.enqueue(packets, now: 1), 2)
        let item = try XCTUnwrap(queue.nextSubmission())
        XCTAssertEqual(item.packet.sequence, 1)
        XCTAssertEqual(queue.discardExpired(now: 11), 1)
        let trace = try XCTUnwrap(queue.dispatchTrace)
        XCTAssertEqual(trace[0], .evicted)
        XCTAssertEqual(trace[1], .inFlight)
        XCTAssertEqual(trace[2], .queueExpired)
        XCTAssertEqual(trace[3], .invalid)
        XCTAssertEqual(Set(RelayCaptureGrants.Rejection.allCases.map { $0.dispatchState.rawValue }).count, 7)
    }

    func testBoundedTraceWrapSparseAndDuplicateIDs() throws {
        var t = RelayPacketDispatch()
        t.record(.max, .pending)
        t.record(1, .pending)
        t.record(.max, .completed)
        t.record(1, .pending)
        t.record(1, .sendFailed)
        t.record(8191, .pending)
        XCTAssertEqual(t[.max], .completed)
        XCTAssertEqual(t[0], .unknown)
        XCTAssertEqual(t[1], .ambiguous)
        XCTAssertEqual(t[8191], .unknown)
        XCTAssertTrue(t.truncated)
        XCTAssertEqual(t.span, 3)
        XCTAssertEqual(try JSONDecoder().decode(RelayPacketDispatch.self, from: JSONEncoder().encode(t)), t)
        let bad = Data(#"{"first":1,"statesV1":"/w==","truncated":false}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(RelayPacketDispatch.self, from: bad))
    }
}
#endif
