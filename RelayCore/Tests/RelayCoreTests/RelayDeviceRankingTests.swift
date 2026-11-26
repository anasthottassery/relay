import XCTest
@testable import RelayCore

final class RelayDeviceRankingTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func testNewDeviceCanBePinnedWithoutInventingSuccessfulConnections() {
        var store = RelayDeviceHistoryStore(data: nil, save: { _ in })
        XCTAssertTrue(store.prefer("new-mac"))
        XCTAssertEqual(store.preferredID, "new-mac")
        XCTAssertNil(store.records["new-mac"]?.lastSuccess)
        XCTAssertTrue(store.records["new-mac"]?.days.isEmpty == true)
    }
    func testOneTwoAndManyDevicesHaveDeterministicOrder() {
        let policy = RelayDeviceRanking()
        for count in [1, 2, 7] {
            let devices = (0..<count).reversed().map {
                RelayDeviceRanking.Device(id: String($0), available: true, trusted: true)
            }
            XCTAssertEqual(policy.ordered(devices, now: now).map(\.id), (0..<count).map(String.init))
        }
    }
    func testPinAvailabilityTrustAndCooldown() {
        let policy = RelayDeviceRanking()
        let offline = RelayDeviceRanking.Device(id: "offline", available: false, trusted: true, pinned: true)
        let fresh = RelayDeviceRanking.Device(id: "fresh", available: true, trusted: true)
        let pinned = RelayDeviceRanking.Device(id: "pin", available: true, trusted: true, pinned: true)
        let revoked = RelayDeviceRanking.Device(id: "revoked", available: true, trusted: false)
        let cooling = RelayDeviceRanking.Device(id: "cooling", available: true, trusted: true, cooldownUntil: now.addingTimeInterval(60))
        XCTAssertEqual(policy.ordered([offline, fresh, pinned], now: now).map(\.id), ["pin", "fresh", "offline"])
        XCTAssertTrue(fresh.eligible(now: now))
        XCTAssertFalse(revoked.eligible(now: now))
        XCTAssertFalse(cooling.eligible(now: now))
    }
    func testHistoryDecayAndBoundedBuckets() {
        var history = RelayDeviceRanking.History()
        for day in 0..<80 {
            history.record(success: true, explicitSelection: false, now: now.addingTimeInterval(Double(day) * 86400))
        }
        XCTAssertEqual(history.days.count, 30)
        XCTAssertNil(history.lastSelection)
        var device = RelayDeviceRanking.Device(id: "a", available: true, trusted: true)
        device.history.record(success: true, explicitSelection: true, now: now)
        let policy = RelayDeviceRanking()
        XCTAssertGreaterThan(policy.score(device, now: now), policy.score(device, now: now.addingTimeInterval(40 * 86400)))
        XCTAssertEqual(policy.score(device, now: now), policy.score(device, now: now.addingTimeInterval(-1)))
    }
    func testFreezeAndDuplicateEventsPreserveSelection() {
        let devices = ["a", "b", "a"].map { RelayDeviceRanking.Device(id: $0, available: true, trusted: true) }
        XCTAssertEqual(RelayDeviceRanking().ordered(devices, now: now, previous: ["b", "a"], freeze: true).map(\.id), ["b", "a"])
    }
    func testCorruptPersistenceAndFailedWritesRemainUsable() {
        enum Failure: Error { case disk }
        var store = RelayDeviceHistoryStore(data: Data("invalid".utf8), clock: { self.now }, save: { _ in throw Failure.disk })
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertFalse(store.record(id: "mac", success: true, explicitSelection: true))
        XCTAssertEqual(store.records["mac"]?.days.first?.successes, 1)
    }
    func testPersistenceRoundTripAndForget() {
        var saved: Data?
        var store = RelayDeviceHistoryStore(data: nil, clock: { self.now }, save: { saved = $0 })
        XCTAssertTrue(store.record(id: "mac", success: true, explicitSelection: true))
        XCTAssertTrue(store.prefer("mac"))
        var restored = RelayDeviceHistoryStore(data: saved, clock: { self.now }, save: { _ in })
        XCTAssertEqual(restored.preferredID, "mac")
        XCTAssertEqual(restored.records["mac"]?.lastSuccess, now)
        XCTAssertTrue(restored.forget("mac"))
        XCTAssertNil(restored.preferredID)
        XCTAssertTrue(restored.records.isEmpty)
    }
}
