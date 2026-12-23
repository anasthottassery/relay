import XCTest
@testable import RelayCore

final class RelayMediaFreshnessTests: XCTestCase {
    func testSenderNeverRestampsOldWorkWithANewerGrant() {
        var sender = RelayCaptureGrants()
        XCTAssertNil(sender.stamp(capturedAt: 1, now: 3))
        XCTAssertTrue(sender.receive(RelayMediaGrant(id: 7), now: 50))
        XCTAssertTrue(sender.receive(RelayMediaGrant(id: 9), now: 100))
        XCTAssertFalse(sender.receive(RelayMediaGrant(id: 8), now: 101))
        XCTAssertFalse(sender.receive(RelayMediaGrant(id: 9), now: 102))
        XCTAssertNil(sender.stamp(capturedAt: nil, now: 105))
        XCTAssertNil(sender.stamp(capturedAt: 49, now: 105))
        XCTAssertNil(sender.stamp(capturedAt: 106, now: 105))
        XCTAssertEqual(sender.stamp(capturedAt: 99, now: 105), 7)
        XCTAssertEqual(sender.stamp(capturedAt: 100, now: 105), 9)
        XCTAssertNil(sender.stamp(capturedAt: 100, now: 80_000_100))
        XCTAssertNil(sender.stamp(capturedAt: 300_000_099, now: 300_000_100))
    }

    func testIndependentClocksAndAgingAfterArrival() throws {
        var sender = RelayCaptureGrants()
        var receiver = RelayMediaFreshness()
        let grant = try XCTUnwrap(receiver.issueIfDue(now: 1_000))
        XCTAssertNil(receiver.issueIfDue(now: 50_000_999))
        let mac: UInt64 = 6_000_000_000_000
        sender.receive(grant, now: mac)
        let id = try XCTUnwrap(sender.stamp(capturedAt: mac + 10, now: mac + 11))
        XCTAssertNil(receiver.age(of: id, now: 999))
        XCTAssertEqual(receiver.age(of: id, now: 330_001_000), 330_000_000)
        XCTAssertNil(receiver.age(of: id, now: 410_001_000))
        XCTAssertNil(receiver.age(of: id + 1, now: 1_001))
    }

    func testInvalidateDropsEvenUnexpiredGrantsAndNeverReusesIDs() throws {
        var receiver = RelayMediaFreshness()
        let first = try XCTUnwrap(receiver.issueIfDue(now: 50))
        receiver.invalidate()
        let second = try XCTUnwrap(receiver.issueIfDue(now: 51))
        XCTAssertGreaterThan(second.id, first.id)
        XCTAssertNil(receiver.age(of: first.id, now: 52))
        for i in 1...100 {
            XCTAssertNotNil(receiver.issueIfDue(now: 51 + UInt64(i) * 50_000_000))
        }
        XCTAssertNil(receiver.age(of: second.id, now: 52))
    }
}
