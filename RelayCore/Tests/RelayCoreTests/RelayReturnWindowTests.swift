#if DEBUG
import XCTest
@testable import RelayCore

final class RelayReturnWindowTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    private func fragment(_ monitor: inout RelayMediaMonitor, _ time: UInt64, valid: Bool = true) {
        monitor.fragment(sequence: UInt32(truncatingIfNeeded: time), grantID: 1, now: time * ms)
        monitor.checkedFragment(eligible: valid, now: time * ms)
    }

    func testCompletedPhasesAndEmptySlotsStraddleFirstAssembly() {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        fragment(&m, 0)
        fragment(&m, 100)
        XCTAssertNil(m.returnWindow)
        fragment(&m, 201, valid: false)
        m.output(sequence: 1, empty: true)
        fragment(&m, 212)
        fragment(&m, 213)
        m.assembled(sequence: 1, now: 213 * ms)
        m.lateDuringReturn()
        m.assembled(sequence: 3, now: 214 * ms)
        m.output(sequence: 2, empty: true)
        m.freshOutput(sequence: 3, grantID: 1, now: 225 * ms)
        m.freshOutput(sequence: 4, grantID: 1, now: 235 * ms)
        let counts = m.report.counts, times = m.report.timings
        for key in ["gapFirstIneligible", "gapLateAssemblies", "gapEmptyBeforeAssembly", "gapEmptyAfterAssembly"] {
            XCTAssertEqual(counts[key], 1)
        }
        XCTAssertEqual(times["gapUntilEligible"]?.totalNanoseconds, 11 * ms)
        XCTAssertEqual(times["gapEligibleToAssembly"]?.totalNanoseconds, ms)
        XCTAssertEqual(times["gapAssemblyToSource"]?.totalNanoseconds, 12 * ms)
        XCTAssertEqual(times["gapReturnToSource"]?.totalNanoseconds, 24 * ms)
        XCTAssertEqual(times["gapReturnToSource"]?.sampleCount, 1)
    }

    func testProbeAndOrdinaryWindowsNeverShareACompletion() {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        fragment(&m, 0)
        fragment(&m, 150, valid: false)
        m.startedRecovery(.staleFragments, now: 270 * ms)
        m.endInterval()
        m.echo(.accepted(age: 20 * ms), grantID: 2, now: 290 * ms)
        m.grant(RelayMediaGrant(id: 3), now: 295 * ms, received: false)
        fragment(&m, 300, valid: false)
        m.grant(RelayMediaGrant(id: 4), now: 345 * ms, received: false)
        fragment(&m, 420)
        m.assembled(sequence: 12, now: 425 * ms)
        m.freshOutput(sequence: 12, grantID: 4, now: 455 * ms)
        XCTAssertEqual(m.report.counts["gapReturnProbed"], 1)
        XCTAssertEqual(m.report.counts["gapDuringEchoReturn"], 1)
        XCTAssertEqual(m.report.counts["echoFirstIneligible"], 1)
        XCTAssertNil(m.report.timings["gapReturnToSource"])
        let times = m.report.timings
        XCTAssertEqual(times["echoToRenewal"]?.totalNanoseconds, 5 * ms)
        XCTAssertEqual(times["renewalToEligible"]?.totalNanoseconds, 125 * ms)
        XCTAssertEqual(times["echoToFragment"]?.totalNanoseconds, 10 * ms)
        XCTAssertEqual(times["echoUntilEligible"]?.totalNanoseconds, 130 * ms)
        XCTAssertEqual(times["echoEligibleToAssembly"]?.totalNanoseconds, 5 * ms)
        XCTAssertEqual(times["echoAssemblyToSource"]?.totalNanoseconds, 30 * ms)
        XCTAssertEqual(times["echoReturnToSource"], times["echoToFreshOutput"])
    }

    func testPartialOrBufferedSourceDoesNotInventAnAssembly() {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        fragment(&m, 0)
        fragment(&m, 160)
        m.freshOutput(sequence: 1, grantID: 1, now: 161 * ms)
        m.assembled(sequence: 2, now: 162 * ms)
        XCTAssertEqual(m.report.counts["gapSourceBeforeAssembly"], 1)
        XCTAssertEqual(m.report.timings["gapReturnToSource"]?.totalNanoseconds, ms)
        XCTAssertNil(m.report.timings["gapAssemblyToSource"])
        XCTAssertNil(m.report.timings["gapUntilEligible"])
    }

    func testOverlappingGapResetAndStopNeverClaimAFreshOutput() {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        fragment(&m, 0)
        fragment(&m, 110)
        fragment(&m, 220)
        m.endInterval()
        fragment(&m, 500)
        fragment(&m, 650)
        m.interruptRecovery(now: 660 * ms)
        m.endInterval()
        m.freshOutput(sequence: 2, grantID: 1, now: 700 * ms)
        XCTAssertEqual(m.report.counts["gapReturnStarted"], 3)
        XCTAssertEqual(m.report.counts["gapReturnSuperseded"], 1)
        XCTAssertEqual(m.report.counts["gapReturnReset"], 2)
        XCTAssertNil(m.report.timings["gapReturnToSource"])
    }

    func testWindowCountsContinueAfterIncidentCapAndCanBeDisabled() {
        for enabled in [true, false] {
            var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: enabled)
            fragment(&m, 0)
            for i in 1...130 {
                let t = UInt64(i) * 120
                fragment(&m, t)
                m.freshOutput(sequence: UInt32(i), grantID: 1, now: t * ms)
            }
            XCTAssertEqual(m.report.omittedIncidents, 2)
            XCTAssertEqual(m.report.timings["gapReturnToSource"]?.sampleCount, enabled ? 130 : nil)
        }
    }
}
#endif
