import XCTest
@testable import RelayCore

final class RelayPlayoutDiagnosticsTests: XCTestCase {
    func testWholeRunHistogramUsesAdjacentDeadlinesAndNonMutatingSnapshots() {
        var summary = RelayPlayoutDiagnostics()
        summary.arrival(now: 0, targetPackets: 3)
        func output(_ sequence: UInt32, retained: Int = 0, concealed: Bool = true) {
            summary.output(now: 1_010_000_000, sequence: sequence, concealed: concealed,
                           targetPackets: 3, retainedPartialFrames: retained)
        }
        summary.output(now: 999_999_999, sequence: .max - 1, concealed: true, targetPackets: 3)
        output(.max)
        XCTAssertEqual(summary.context["postWarmupWholeRuns1"], "1")
        output(0)
        output(1, retained: 120)
        output(2)
        output(4) // Skipped sequence splits the run.
        output(5)
        output(6)
        output(7, concealed: false)
        for sequence in UInt32(8)...13 { output(sequence) }
        summary.endRun() // Backlog reset, even when sequence numbers are adjacent.
        output(14)
        summary.endInterval()
        XCTAssertEqual(summary.context["postWarmupWholeRuns1"], "2")
        XCTAssertEqual(summary.context["postWarmupWholeRuns2"], "1")
        XCTAssertEqual(summary.context["postWarmupWholeRuns3To5"], "1")
        XCTAssertEqual(summary.context["postWarmupWholeRuns6Plus"], "1")
    }

    func testStartupAndRecurringConcealmentRemainDistinct() {
        var summary = RelayPlayoutDiagnostics()
        summary.arrival(now: 0, targetPackets: 8)
        summary.output(now: 999_999_999, sequence: 0, concealed: true, targetPackets: 8)
        summary.output(now: 1_000_000_000, sequence: 1, concealed: true, targetPackets: 8)
        summary.arrival(now: 1_010_000_000, targetPackets: 30)
        summary.output(now: 1_020_000_000, sequence: 2, concealed: false, targetPackets: 30)
        summary.output(now: 1_030_000_000, sequence: 3, concealed: true, targetPackets: 30)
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
        summary.output(now: 3_000_000_000, sequence: 4, concealed: true, targetPackets: 8)
        summary.arrival(now: 4_000_000_000, targetPackets: 8)
        summary.output(now: 4_080_000_000, sequence: 5, concealed: true, targetPackets: 8)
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
