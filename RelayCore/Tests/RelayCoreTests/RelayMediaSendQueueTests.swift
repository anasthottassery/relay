import XCTest
@testable import RelayCore

final class RelayMediaSendQueueTests: XCTestCase {
    private func packet(_ sequence: UInt32) -> RelayPacket {
        RelayPacket(type: .audio, sequence: sequence,
                    payload: Data(repeating: UInt8(sequence), count: 3840))
    }

    func testFullCaptureBurstDrainsInOrderWithoutExceedingSubmissionLimit() throws {
        var queue = RelayMediaSendQueue()
        let packets = (0..<12).map { packet(UInt32($0)) }
        XCTAssertEqual(queue.enqueue(packets, now: 0), 0)
        var tokens: [UUID] = []
        var submitted: [RelayPacket] = []
        repeat {
            while let next = queue.nextSubmission() {
                tokens.append(next.token)
                submitted.append(next.packet)
            }
            XCTAssertLessThanOrEqual(queue.inFlightCount, 4)
            XCTAssertLessThanOrEqual(queue.count, 12)
            if !tokens.isEmpty { queue.complete(tokens.removeFirst()) }
        } while queue.count > 0
        XCTAssertEqual(submitted.map(\.sequence), packets.map(\.sequence))
        XCTAssertEqual(submitted.map(\.payload), packets.map(\.payload))
    }

    func testOverloadEvictsOldestUnsentButNeverSubmittedPacket() throws {
        var queue = RelayMediaSendQueue(capacity: 3, maximumInFlight: 1)
        XCTAssertEqual(queue.enqueue([packet(0), packet(1), packet(2)], now: 0), 0)
        let first = try XCTUnwrap(queue.nextSubmission())
        XCTAssertEqual(queue.enqueue([packet(3), packet(4)], now: 1), 2)
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.inFlightCount, 1)
        XCTAssertNil(queue.nextSubmission())
        queue.complete(first.token)
        let second = try XCTUnwrap(queue.nextSubmission())
        XCTAssertEqual(second.packet.sequence, 3)
        queue.complete(second.token)
        XCTAssertEqual(queue.nextSubmission()?.packet.sequence, 4)
    }

    func testCapacityOccupiedBySubmittedPacketsRejectsNewPacket() throws {
        var queue = RelayMediaSendQueue(capacity: 1, maximumInFlight: 1)
        queue.enqueue([packet(0)], now: 0)
        let first = try XCTUnwrap(queue.nextSubmission())
        XCTAssertEqual(queue.enqueue([packet(1)], now: 1), 1)
        XCTAssertEqual(queue.count, 1)
        queue.complete(first.token)
        XCTAssertNil(queue.nextSubmission())
    }

    func testStalledPendingWorkExpiresAtDeadlineAndFreshWorkSurvives() throws {
        var queue = RelayMediaSendQueue(capacity: 3, maximumInFlight: 1)
        queue.enqueue([packet(0), packet(1)], now: 100)
        let first = try XCTUnwrap(queue.nextSubmission())
        XCTAssertEqual(queue.discardExpired(now: 80_000_099), 0)
        XCTAssertEqual(queue.enqueue([packet(2)], now: 80_000_100), 1)
        queue.complete(first.token)
        XCTAssertEqual(queue.nextSubmission()?.packet.sequence, 2)
        XCTAssertEqual(queue.pendingCount, 0)
    }

    func testResetAndDuplicateCompletionsCannotReleaseNewReservations() throws {
        var queue = RelayMediaSendQueue(capacity: 2, maximumInFlight: 1)
        queue.enqueue([packet(0), packet(1)], now: 0)
        let old = try XCTUnwrap(queue.nextSubmission())
        queue.reset()
        XCTAssertEqual(queue.count, 0)
        queue.enqueue([packet(2)], now: 1)
        let current = try XCTUnwrap(queue.nextSubmission())
        queue.complete(old.token)
        XCTAssertEqual(queue.inFlightCount, 1)
        queue.complete(current.token)
        queue.complete(current.token)
        XCTAssertEqual(queue.count, 0)
    }

    func testInvalidPacketsDoNotEvictValidPendingWork() {
        var queue = RelayMediaSendQueue(capacity: 1, maximumInFlight: 1)
        queue.enqueue([packet(0)], now: 0)
        let invalid = [
            RelayPacket(type: .control, sequence: 1, payload: Data([1])),
            RelayPacket(type: .audio, sequence: 2, payload: Data()),
            RelayPacket(type: .audio, sequence: 3, payload: Data(repeating: 1, count: 3841))
        ]
        XCTAssertEqual(queue.enqueue(invalid, now: 1), 3)
        XCTAssertEqual(queue.nextSubmission()?.packet.sequence, 0)
    }
}
