import XCTest
@testable import RelayCore

final class RelayListenerRetryPolicyTests: XCTestCase {
    func testRepeatedFailuresExhaustBudgetWithoutBusyLoop() throws {
        var policy = RelayListenerRetryPolicy()
        var delays: [Int] = []
        for _ in 0..<100 {
            if let retry = policy.schedule() {
                delays.append(retry.delaySeconds)
                XCTAssertNil(policy.schedule()) // duplicate event cannot queue another retry
                XCTAssertTrue(policy.consume(retry.id))
                XCTAssertFalse(policy.consume(retry.id))
            }
        }
        XCTAssertEqual(delays, [1, 2, 4])
        XCTAssertEqual(policy.attemptCount, 3)
    }
    func testStopOrManualRetryInvalidatesPreviouslyQueuedWork() throws {
        var policy = RelayListenerRetryPolicy()
        let stale = try XCTUnwrap(policy.schedule())
        policy.reset()
        let current = try XCTUnwrap(policy.schedule())
        XCTAssertFalse(policy.consume(stale.id))
        XCTAssertEqual(current.delaySeconds, 1)
        XCTAssertTrue(policy.consume(current.id))
    }
}
