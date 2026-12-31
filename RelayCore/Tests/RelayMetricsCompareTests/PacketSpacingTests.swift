import XCTest
import RelayCore
@testable import RelayMetricsCompare

final class PacketSpacingTests: XCTestCase {
    typealias Row = (UInt32, Int, UInt64)

    private func trace(_ rows: [Row], base: UInt64 = 0, resetAt: Int? = nil) throws -> RelayDeliveryTrace {
        var monitor = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        for (i, row) in rows.enumerated() {
            if resetAt == i { monitor.endInterval() }
            let now = base + row.2 * 1_000_000
            if row.1 < 0 { monitor.grant(RelayMediaGrant(id: UInt64(row.0)), now: now, received: false) }
            else { monitor.traceFragment(sequence: row.0, index: row.1, count: 2, now: now) }
        }
        return try XCTUnwrap(monitor.report.deliveryTrace)
    }

    func testSpacingAcrossWrapWithUnrelatedOriginsAndBurst() throws {
        let sender = try trace([(.max, 1, 0), (0, 0, 10), (0, 1, 10), (1, 0, 20)])
        let phone = try trace([(.max, 1, 0), (0, 0, 150), (0, 1, 151), (1, 0, 156)], base: 50_000_000_000)
        let result = PacketSpacing(source: sender, destination: phone, grants: false)
        XCTAssertEqual(result.matched, 4)
        XCTAssertEqual(result.gaps.count, 1)
        let gap = try XCTUnwrap(result.gaps.first)
        XCTAssertEqual(gap.sourceUS, 10_000)
        XCTAssertEqual(gap.destinationUS, 150_000)
        XCTAssertEqual(gap.followingWithin5ms, 1)
    }

    func testNeverCompareAcrossIntervalsOrInferDelayFromSkippedEvents() throws {
        let a: [Row] = [(1, 0, 0), (1, 1, 110), (2, 0, 225)]
        let input = try trace(a)
        let result = PacketSpacing(source: try trace(a, resetAt: 1),
                                   destination: try trace(a, resetAt: 2), grants: false)
        XCTAssertEqual(result.discontinuous, 1)
        XCTAssertTrue(result.gaps.isEmpty)
        let skipped = PacketSpacing(source: input, destination: try trace([a[0], a[2]]), grants: false)
        XCTAssertEqual(skipped.discontinuous, 1)
        let reversed = PacketSpacing(source: input, destination: try trace([(1, 1, 0), (1, 0, 125)]), grants: false)
        XCTAssertEqual(reversed.reordered, 1)
        let duplicate = PacketSpacing(source: input, destination: try trace(a + [a[2]]), grants: false)
        XCTAssertEqual(duplicate.ambiguous, 1)
        XCTAssertEqual(duplicate.matched, 2)
    }

    func testPostGapBatchRequiresConsecutiveMatchedIDsOnBothSides() throws {
        let a = try trace([(1, 1, 0), (2, 0, 10), (2, 1, 10), (3, 0, 32), (3, 1, 33)])
        let b: [Row] = [(1, 1, 0), (2, 0, 140), (2, 1, 141), (3, 0, 145), (3, 1, 146)]
        let result = try PacketSpacing(source: a, destination: trace(b), grants: false)
        let g = try XCTUnwrap(result.gaps.first)
        XCTAssertEqual(g.distinctIDs, 2)
        XCTAssertEqual(g.sourceSpanUS, 22_000)
        XCTAssertEqual(g.destinationSpanUS, 5_000)
        XCTAssertTrue(result.summary.joined().contains("1 spanning >20 ms"))
        let cut = try PacketSpacing(source: a, destination: trace(b, resetAt: 3), grants: false)
        XCTAssertEqual(cut.gaps.first?.distinctIDs, 1)
        let skipped = try PacketSpacing(source: a, destination: trace([b[0], b[1], b[3]]), grants: false)
        XCTAssertEqual(skipped.gaps.first?.followingWithin5ms, 0)
    }

    func testGrantBatchDoesNotCrossSenderReset() throws {
        let a: [Row] = [(50, -1, 0), (51, -1, 50), (52, -1, 100), (53, -1, 150)]
        let b = try trace([(50, -1, 0), (51, -1, 150), (52, -1, 150), (53, -1, 152)])
        let result = try PacketSpacing(source: trace(a, resetAt: 3), destination: b, grants: true)
        XCTAssertEqual(result.gaps.first?.distinctIDs, 2)
        XCTAssertEqual(result.gaps.first?.sourceSpanUS, 50_000)
        XCTAssertEqual(result.gaps.first?.destinationSpanUS, 0)
    }

    func testGrantNamespaceAndExactThreshold() throws {
        let a = try trace([(1, -1, 0), (1, 0, 25), (2, -1, 50), (3, -1, 100)])
        let b = try trace([(1, -1, 0), (2, -1, 100), (3, -1, 201)])
        let result = PacketSpacing(source: a, destination: b, grants: true)
        XCTAssertEqual(result.matched, 3)
        XCTAssertEqual(result.gaps.map(\.sourceUS), [50_000])
        XCTAssertEqual(result.gaps.map(\.destinationUS), [101_000])
    }
}
