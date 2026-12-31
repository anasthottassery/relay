import XCTest
import RelayCore
@testable import RelayMetricsCompare

final class PacketReplayTests: XCTestCase {
    private func trace(_ packets: Int, hold: Bool = false, reset: Int? = nil,
                       omit: Int? = nil) throws -> RelayDeliveryTrace {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        for i in 0..<packets {
            if i == reset { m.endInterval() }
            let ms = hold && (30..<46).contains(i) ? 460 : i * 10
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
