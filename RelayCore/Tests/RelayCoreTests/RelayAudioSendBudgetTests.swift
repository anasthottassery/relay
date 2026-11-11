import XCTest
@testable import RelayCore

final class RelayAudioSendBudgetTests: XCTestCase {
    func testBlockedTransportCannotAccumulateMoreThanLimit() throws {
        var budget = RelayAudioSendBudget(limit: 2)
        let first = try XCTUnwrap(budget.reserve())
        _ = try XCTUnwrap(budget.reserve())
        XCTAssertNil(budget.reserve())
        budget.complete(first)
        XCTAssertNotNil(budget.reserve())
        XCTAssertEqual(budget.count, 2)
    }

    func testOldAndDuplicateCompletionsCannotReleaseNewReservations() throws {
        var budget = RelayAudioSendBudget(limit: 1)
        let old = try XCTUnwrap(budget.reserve())
        budget.reset()
        let current = try XCTUnwrap(budget.reserve())
        budget.complete(old)
        XCTAssertNil(budget.reserve())
        budget.complete(current)
        let next = try XCTUnwrap(budget.reserve())
        budget.complete(current)
        XCTAssertEqual(budget.count, 1)
        budget.complete(next)
        XCTAssertEqual(budget.count, 0)
    }
}
