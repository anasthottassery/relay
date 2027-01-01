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

    func testBatchesUseFixedWindowAndIncludeFinalFragmentAtBoundary() throws {
        let a: [Row] = [(7,0,0),(7,1,0),(8,0,10),(8,1,10),(9,0,21),(9,1,21),(10,0,30)]
        let b: [Row] = [(7,0,0),(7,1,101),(8,0,112),(8,1,113),(9,0,120),(9,1,121),(10,0,122)]
        let spacing = try PacketSpacing(source: trace(a), destination: trace(b, base: 9_000_000_000), grants: false)
        let batches = try DeliveryBatches(spacing)
        let w = try XCTUnwrap(batches.windows.first)
        XCTAssertEqual(batches.windows.count, 1)
        XCTAssertTrue(w.split)
        XCTAssertTrue(w.compressed)
        XCTAssertEqual(w.submittedUS, 21_000)
        XCTAssertEqual(w.callbacksUS, 20_000)
        XCTAssertEqual(w.finalParts, [7, 8, 9])
        let cut = try DeliveryBatches(PacketSpacing(source: trace(a), destination: trace(b, resetAt: 4), grants: false))
        XCTAssertEqual(cut.windows.first?.finalParts, [7, 8])
        XCTAssertEqual(cut.windows.first?.compressed, false)
    }

    func testBatchesExcludeSenderStallsExactGapBoundaryAndAmbiguities() throws {
        let a: [Row] = [(1,1,0),(2,0,20),(2,1,41),(3,0,42)]
        let b: [Row] = [(1,1,0),(2,0,100),(2,1,201),(3,0,302)]
        let result = try DeliveryBatches(PacketSpacing(source: trace(a), destination: trace(b), grants: false))
        XCTAssertEqual(result.windows.map(\.returning), [3])
        XCTAssertFalse(try XCTUnwrap(result.windows.first).compressed)
        let duplicate = try DeliveryBatches(PacketSpacing(source: trace(a), destination: trace(b + [b[3]]), grants: false))
        XCTAssertTrue(duplicate.windows.isEmpty)
    }

    func testIsolatesReturnWithoutCrossClockSubtractionOrTouchingEdges() throws {
        let mac = try trace([(1,1,0),(2,0,10),(2,1,11)])
        let phone = try trace([(1,1,0),(5,-1,0),(6,-1,50),(7,-1,75),(8,-1,130),(2,0,130),(2,1,131)],
                              base: 90_000_000_000)
        let result = DeliveryIsolation(source: mac, destination: phone, grants: false)
        let gap = try XCTUnwrap(result.observations.first)
        XCTAssertEqual(gap.oppositeSends, 2)
        XCTAssertEqual(gap.longestQuietUS, 55_000)
        XCTAssertEqual(gap.spacingIncreaseUS, 120_000)
    }

    func testReverseCountsPacketsOnceAndCutsAtResetOrMissingGrant() throws {
        let phone = try trace([(7,-1,0),(8,-1,55)])
        let rows: [Row] = [(7,-1,0),(9,0,10),(9,1,11),(10,0,20),(8,-1,410)]
        let result = try DeliveryIsolation(source: phone, destination: trace(rows), grants: true)
        XCTAssertEqual(result.observations.first?.oppositeSends, 2)
        XCTAssertEqual(result.observations.first?.longestQuietUS, 390_000)
        let cut = try DeliveryIsolation(source: phone, destination: trace(rows, resetAt: 2), grants: true)
        XCTAssertTrue(cut.observations.isEmpty)
        let missing = try DeliveryIsolation(source: trace([(7,-1,0),(9,-1,55)]),
                                            destination: trace([(7,-1,0),(9,-1,410)]), grants: true)
        XCTAssertTrue(missing.observations.isEmpty)
        XCTAssertEqual(missing.excluded, 1)
    }

    func testGrantGrowthUsesPreGapReferenceAndMeasuredLimit() throws {
        let phone = try trace([(3,-1,0),(4,-1,50),(5,-1,100),(6,-1,150),(7,-1,200),(8,-1,250)])
        let mac = try trace([(3,-1,0),(4,-1,495),(5,-1,500),(6,-1,500),(7,-1,501),(8,-1,502)],
                            base: 999_999_999_999)
        let analysis = GrantDelivery(phone: phone, mac: mac, limitMS: 400)
        let b = try XCTUnwrap(analysis.bursts.first)
        XCTAssertEqual(b.growthUS, 445_000)
        XCTAssertEqual(b.last, 6) // Include exactly 5 ms. Never follow a sliding window.
        XCTAssertEqual(b.beyondLimit, 1) // ID 5 is exactly 400 ms above the reference.
        XCTAssertEqual(b.issueSpanUS, 100_000)
        XCTAssertEqual(b.receiptSpanUS, 5_000)
        XCTAssertEqual(GrantDelivery(phone: phone, mac: mac, limitMS: 500).bursts.first?.beyondLimit, 0)
    }

    func testGrantBurstCannotCrossProbeResetOrMissingID() throws {
        let a: [Row] = [(1,-1,0),(2,-1,40),(3,-1,80),(5,-1,120)]
        let b: [Row] = [(1,-1,0),(2,-1,610),(3,-1,611),(5,-1,612)]
        let cut = try GrantDelivery(phone: trace(a, resetAt: 2), mac: trace(b), limitMS: 400)
        XCTAssertEqual(cut.bursts.first?.last, 2)
        let jump = try GrantDelivery(phone: trace(a), mac: trace(b), limitMS: 400)
        XCTAssertEqual(jump.bursts.first?.last, 3)
        let reset = try GrantDelivery(phone: trace(a), mac: trace(b, resetAt: 1), limitMS: 400)
        XCTAssertTrue(reset.bursts.isEmpty)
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

    func testReturnBatchesUsePhoneBoundariesAndCountEachAudioGapOnce() throws {
        let phone = try trace([(1, -1, 0), (2, -1, 25), (1, 1, 50), (3, -1, 50),
                               (4, -1, 75), (5, -1, 100), (6, -1, 160), (2, 0, 200),
                               (7, -1, 200), (8, -1, 220), (9, -1, 281)], base: 70_000_000_000)
        let mac = try trace([(1, 1, 0), (2, 0, 20), (1, -1, 90), (2, -1, 96), (3, -1, 100),
                             (4, -1, 110), (5, -1, 115), (6, -1, 115), (7, -1, 120),
                             (8, -1, 121), (9, -1, 122)])
        let audio = PacketSpacing(source: mac, destination: phone, grants: false)
        let result = audio.grantOverlap(with: PacketSpacing(source: phone, destination: mac, grants: true))
        XCTAssertEqual(result.gaps, 1)
        XCTAssertEqual(result.covered, 1)
        XCTAssertEqual(result.batched, 1)
        XCTAssertEqual(result.inside, 2)
        XCTAssertEqual(result.compressedInside, 2)
        XCTAssertEqual(result.touching, 3)
        XCTAssertEqual(result.outside, 1)
        XCTAssertEqual(result.compressedOutside, 0)
    }

    func testUnmatchedGrantsAndResetsCannotExplainAnAudioGap() throws {
        let phone = try trace([(1, 1, 0), (1, -1, 10), (2, -1, 40), (3, -1, 70), (4, -1, 100), (2, 0, 150)])
        let mac = try trace([(1, 1, 0), (2, 0, 10), (1, -1, 80), (3, -1, 81), (4, -1, 82)], resetAt: 4)
        let audio = PacketSpacing(source: mac, destination: phone, grants: false)
        let result = audio.grantOverlap(with: PacketSpacing(source: phone, destination: mac, grants: true))
        XCTAssertEqual(result.gaps, 1)
        XCTAssertEqual(result.covered, 0)
        XCTAssertEqual(result.batched, 0)
        XCTAssertEqual(result.inside, 0)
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
