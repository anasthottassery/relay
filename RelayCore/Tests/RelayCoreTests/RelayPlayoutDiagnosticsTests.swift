import XCTest
@testable import RelayCore

final class RelayPlayoutDiagnosticsTests: XCTestCase {
    func testStartupAndRecurringConcealmentRemainDistinct() {
        var summary = RelayPlayoutDiagnostics()
        summary.arrival(now: 0, targetPackets: 8)
        summary.output(now: 999_999_999, concealed: true, targetPackets: 8)
        summary.output(now: 1_000_000_000, concealed: true, targetPackets: 8)
        summary.arrival(now: 1_010_000_000, targetPackets: 30)
        summary.output(now: 1_020_000_000, concealed: false, targetPackets: 30)
        summary.output(now: 1_030_000_000, concealed: true, targetPackets: 30)
        let report = summary.context
        XCTAssertEqual(report["streamPlayoutPackets"], "4")
        XCTAssertEqual(report["streamConcealedPackets"], "3")
        XCTAssertEqual(report["postWarmupPlayoutPackets"], "3")
        XCTAssertEqual(report["postWarmupConcealedPackets"], "2")
        XCTAssertEqual(report["postWarmupConcealedAtMaxTarget"], "1")
    }

    func testPausePreservesPeakButResetsArrivalAndWarmupClocks() {
        var summary = RelayPlayoutDiagnostics()
        summary.arrival(now: 10, targetPackets: 8)
        summary.arrival(now: 260_000_010, targetPackets: 28)
        summary.endInterval()
        summary.output(now: 3_000_000_000, concealed: true, targetPackets: 8)
        summary.arrival(now: 4_000_000_000, targetPackets: 8)
        summary.output(now: 4_080_000_000, concealed: true, targetPackets: 8)
        summary.endInterval()
        let report = summary.context
        XCTAssertEqual(report["activePlayoutIntervals"], "2")
        XCTAssertEqual(report["activeMaxCompletePacketGapNanoseconds"], "260000000")
        XCTAssertEqual(report["deadlinePeakTargetMilliseconds"], "280")
        XCTAssertEqual(report["streamConcealedPackets"], "1")
        XCTAssertEqual(report["postWarmupConcealedPackets"], "0")
        XCTAssertEqual(RelayPlayoutDiagnostics().context["activePlayoutIntervals"], "0")
    }
}
