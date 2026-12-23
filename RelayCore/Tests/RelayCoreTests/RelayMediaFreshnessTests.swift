import XCTest
@testable import RelayCore

final class RelayMediaFreshnessTests: XCTestCase {
    func testBacklogNeedsRecentEchoAndNewCapture() throws {
        var receiver = RelayMediaFreshness()
        var sender = RelayCaptureGrants()
        let old = try XCTUnwrap(receiver.issueIfDue(now: 0))
        sender.receive(old, now: 5)
        receiver.assembled(now: 10)
        receiver.rejectedFragment(now: 15)
        receiver.assembled(now: 20) // a straggler during healthy playback
        XCTAssertFalse(receiver.beginRecoveryIfNeeded(now: 130_000_000))
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 450_000_020))
        XCTAssertFalse(receiver.beginRecoveryIfNeeded(now: 450_000_021))
        let probe = try XCTUnwrap(receiver.issueIfDue(now: 450_000_021))
        XCTAssertTrue(probe.probe)
        sender.receive(probe, now: 100)
        XCTAssertFalse(sender.receive(old, now: 101))
        XCTAssertNil(sender.stamp(capturedAt: 105, now: 106))
        XCTAssertNil(receiver.age(of: probe.id, now: 450_000_025))
        XCTAssertFalse(receiver.acceptEcho(old, now: 451_000_000))
        XCTAssertFalse(receiver.acceptEcho(probe, now: 750_000_000))
        let fresh = try XCTUnwrap(receiver.issueIfDue(now: 751_000_000))
        sender.receive(fresh, now: 110)
        XCTAssertTrue(receiver.acceptEcho(fresh, now: 755_000_000))
        XCTAssertFalse(receiver.acceptEcho(fresh, now: 756_000_000))
        let resumed = try XCTUnwrap(receiver.issueIfDue(now: 756_000_000))
        XCTAssertFalse(resumed.probe)
        sender.receive(resumed, now: 120)
        XCTAssertNil(sender.stamp(capturedAt: 119, now: 121))
        XCTAssertEqual(sender.stamp(capturedAt: 120, now: 121), resumed.id)
        XCTAssertFalse(receiver.beginRecoveryIfNeeded(now: 2_000_000_000))
    }

    func testRecoveryCanUseASlowerPathAfterOneSecond() throws {
        var receiver = RelayMediaFreshness()
        receiver.assembled(now: 0)
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 500_000_000))
        let early = try XCTUnwrap(receiver.issueIfDue(now: 500_000_000))
        XCTAssertFalse(receiver.acceptEcho(early, now: 650_000_000))
        let later = try XCTUnwrap(receiver.issueIfDue(now: 1_600_000_000))
        XCTAssertTrue(receiver.acceptEcho(later, now: 1_750_000_000))
    }

    func testPauseDuringRecoveryInvalidatesTheOutstandingProbe() throws {
        var receiver = RelayMediaFreshness()
        receiver.rejectedFragment(now: 0)
        XCTAssertTrue(receiver.beginRecoveryIfNeeded(now: 120_000_000))
        let probe = try XCTUnwrap(receiver.issueIfDue(now: 121_000_000))
        receiver.invalidate()
        XCTAssertFalse(receiver.acceptEcho(probe, now: 122_000_000))
        XCTAssertFalse(receiver.probing)
        XCTAssertNil(receiver.age(of: probe.id, now: 125_000_000))
    }

    func testExpiredOutputsAlsoTriggerRecoveryWithNewPacketsArriving() {
        var receiver = RelayMediaFreshness()
        for time in 1...3 {
            receiver.assembled(now: UInt64(time))
            XCTAssertNil(receiver.checkOutput(id: 88, now: UInt64(time)))
            XCTAssertEqual(receiver.beginRecoveryIfNeeded(now: UInt64(time)), time == 3)
        }
    }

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
