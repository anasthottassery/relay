import XCTest
@testable import RelayCore

final class RelayAudioSendQueueTests: XCTestCase {
    private func packet(_ sequence: UInt32) -> RelayPacket {
        RelayPacket(type: .audio, sequence: sequence, payload: Data([UInt8(sequence)]))
    }

    func testCaptureBurstWaitsForCompletionsAndPreservesFIFO() throws {
        var queue = RelayAudioSendQueue()
        for sequence in 0..<20 { XCTAssertTrue(queue.enqueue(packet(UInt32(sequence)))) }
        var inFlight: [UUID] = []
        var sent: [UInt32] = []
        while let submission = queue.nextSubmission() {
            inFlight.append(submission.token)
            sent.append(submission.packet.sequence)
        }
        XCTAssertEqual(sent, [0, 1, 2, 3])
        XCTAssertEqual(queue.pendingCount, 16)
        while !inFlight.isEmpty {
            queue.complete(inFlight.removeFirst())
            while let submission = queue.nextSubmission() {
                inFlight.append(submission.token)
                sent.append(submission.packet.sequence)
            }
            XCTAssertLessThanOrEqual(queue.inFlightCount, 4)
        }
        XCTAssertEqual(sent, Array(0..<20))
        XCTAssertEqual(queue.count, 0)
    }

    func testSustainedStallBoundsPendingAndSubmittedTogether() throws {
        var queue = RelayAudioSendQueue(capacity: 3, maximumInFlight: 1)
        XCTAssertTrue(queue.enqueue(packet(0)))
        let first = try XCTUnwrap(queue.nextSubmission())
        XCTAssertTrue(queue.enqueue(packet(1)))
        XCTAssertTrue(queue.enqueue(packet(2)))
        XCTAssertFalse(queue.enqueue(packet(3)))
        XCTAssertEqual(queue.count, 3)
        XCTAssertNil(queue.nextSubmission())
        queue.complete(first.token)
        XCTAssertTrue(queue.enqueue(packet(3)))
        XCTAssertEqual(queue.nextSubmission()?.packet.sequence, 1)
    }

    func testStopDropsUnsentAudioButRetainsOutstandingReservation() throws {
        var queue = RelayAudioSendQueue(capacity: 3, maximumInFlight: 1)
        XCTAssertTrue(queue.enqueue(packet(0)))
        let old = try XCTUnwrap(queue.nextSubmission())
        XCTAssertTrue(queue.enqueue(packet(1)))
        queue.discardPending()
        XCTAssertTrue(queue.enqueue(packet(2)))
        XCTAssertNil(queue.nextSubmission())
        queue.complete(old.token)
        let current = try XCTUnwrap(queue.nextSubmission())
        XCTAssertEqual(current.packet.sequence, 2)
        queue.complete(old.token)
        XCTAssertEqual(queue.inFlightCount, 1)
    }

    func testReconnectAndDuplicateCallbacksCannotReleaseNewWork() throws {
        var queue = RelayAudioSendQueue(capacity: 2, maximumInFlight: 1)
        XCTAssertTrue(queue.enqueue(packet(0)))
        let old = try XCTUnwrap(queue.nextSubmission())
        queue.reset()
        XCTAssertTrue(queue.enqueue(packet(1)))
        let current = try XCTUnwrap(queue.nextSubmission())
        queue.complete(old.token)
        XCTAssertEqual(queue.count, 1)
        queue.complete(current.token)
        queue.complete(current.token)
        XCTAssertEqual(queue.count, 0)
    }
}
