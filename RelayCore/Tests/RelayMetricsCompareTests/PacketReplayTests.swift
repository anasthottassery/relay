import XCTest
import RelayCore
@testable import RelayMetricsCompare

final class PacketReplayTests: XCTestCase {
    private func trace(_ packets: Int, hold: Bool = false, reset: Int? = nil,
                       omit: Int? = nil, drainMS: Int? = nil) throws -> RelayDeliveryTrace {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        for i in 0..<packets {
            if i == reset { m.endInterval() }
            var ms = i * 10
            if hold && (30..<46).contains(i) { ms = 460 }
            if let drainMS, (90...106).contains(i) { ms = 1060 + (i == 90 ? 0 : drainMS) }
            for index in 0..<2 where i * 2 + index != omit {
                m.traceFragment(sequence: UInt32.max &- 49 &+ UInt32(i), index: index, count: 2,
                                now: UInt64(ms) * 1_000_000)
            }
        }
        return try XCTUnwrap(m.report.deliveryTrace)
    }

    func testSameFragmentsCanMissDeadlinesAfterAStopAndBurst() throws {
        let spacing = try PacketSpacing(source: trace(150), destination: trace(150, hold: true), grants: false)
        let replay = try PacketReplay(spacing: spacing)
        for phase in 0..<5 {
            let a = try replay.score(using: \.source, phaseMS: phase)
            let b = try replay.score(using: \.destination, phaseMS: phase)
            XCTAssertEqual(a, PacketReplay.Score(slots: 150))
            XCTAssertEqual(b.slots, a.slots)
            XCTAssertGreaterThan(b.whole, 0)
            XCTAssertEqual(b, try replay.score(using: \.destination, phaseMS: phase))
        }
    }

    func testDrainOnlyMovesTheOriginalBurstWithinTheSelectedDistance() {
        let t: [UInt32] = [0, 100_000, 100_100, 201_000, 202_000, 206_000, 206_001, 307_000, 307_500]
        XCTAssertEqual(PacketReplay.draining(t, withinUS: 0), t)
        XCTAssertEqual(PacketReplay.draining(t, withinUS: 1_000),
                       [0, 100_000, 100_100, 201_000, 201_000, 206_000, 206_001, 307_000, 307_000])
        XCTAssertEqual(PacketReplay.draining(t, withinUS: 5_000),
                       [0, 100_000, 100_100, 201_000, 201_000, 201_000, 206_001, 307_000, 307_000])
    }

    func testFasterDrainCanMeetOneDeadlineButCannotFillThePrecedingHole() throws {
        let before = try trace(150, hold: true, drainMS: 4)
        let instant = try trace(150, hold: true, drainMS: 0)
        let sender = try trace(150)
        let replay = try PacketReplay(spacing: PacketSpacing(source: sender, destination: before, grants: false))
        let reference = try PacketReplay(spacing: PacketSpacing(source: sender, destination: instant, grants: false))
        // The first outage grows the adaptive target. At the second outage,
        // the 1062 ms tick falls between the return at 1060 and the rest at 1064.
        let baseline = try replay.simulate(using: \.destination, phaseMS: 2, drainUS: 0)
        let narrow = try replay.simulate(using: \.destination, phaseMS: 2, drainUS: 1_000)
        let fast = try replay.simulate(using: \.destination, phaseMS: 2, drainUS: 5_000)
        XCTAssertEqual(narrow.score, baseline.score)
        XCTAssertEqual(fast.score, try reference.score(using: \.destination, phaseMS: 2))
        XCTAssertEqual(fast.score.whole + 1, baseline.score.whole)
        XCTAssertGreaterThan(fast.score.whole, 0)
        XCTAssertEqual(fast.handoffs.map(\.tick), baseline.handoffs.map(\.tick))
        XCTAssertEqual(fast.changes(from: baseline).newlyOnTime, 1)
        XCTAssertEqual(narrow.changes(from: baseline).newlyOnTime, 0)
    }

    func testLaterHandoffAloneCannotMakeAnArrivalOnTimeAtTheOriginalTick() {
        let original = PacketReplay.Run(handoffs: [.init(tick: 10, lastFragment: 12),
                                                   .init(tick: 20, lastFragment: 22)])
        let changed = PacketReplay.Run(handoffs: [.init(tick: 15, lastFragment: 12),
                                                  .init(tick: 15, lastFragment: 20)])
        let delta = changed.changes(from: original)
        XCTAssertEqual(delta.newlyOnTime, 1)
        XCTAssertEqual(delta.earlier, 1)
        XCTAssertEqual(delta.later, 1)
    }

    func testNoGapPreservesEveryHandoffAndMissAtAllPhases() throws {
        let t = try trace(120)
        let replay = try PacketReplay(spacing: PacketSpacing(source: t, destination: t, grants: false))
        for phase in 0..<5 {
            let actual = try replay.simulate(using: \.destination, phaseMS: phase, drainUS: 0)
            let fast = try replay.simulate(using: \.destination, phaseMS: phase, drainUS: 5_000)
            XCTAssertEqual(actual.score, fast.score)
            XCTAssertEqual(actual.handoffs.map(\.tick), fast.handoffs.map(\.tick))
            XCTAssertEqual(fast.changes(from: actual).newlyOnTime, 0)
        }
    }

    func testCutsAtSkippedFragmentAndResetTrimIncompleteEdges() throws {
        let a = try trace(320, reset: 210)
        let b = try trace(320, omit: 201)
        let replay = try PacketReplay(spacing: PacketSpacing(source: a, destination: b, grants: false))
        XCTAssertEqual(replay.windows.map { $0.count / 2 }, [100, 109, 110])
        XCTAssertEqual(try replay.score(using: \.destination, phaseMS: 0), PacketReplay.Score(slots: 319))
    }

    func testRefusesInsufficientCoverageAndGrantOnlyInput() throws {
        let a = try trace(99)
        XCTAssertThrowsError(try PacketReplay(spacing: PacketSpacing(source: a, destination: a, grants: false)))
        XCTAssertThrowsError(try PacketReplay(spacing: PacketSpacing(source: a, destination: a, grants: true)))
    }
}
