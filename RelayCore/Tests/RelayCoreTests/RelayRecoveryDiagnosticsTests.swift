import XCTest
@testable import RelayCore

final class RelayRecoveryDiagnosticsTests: XCTestCase {
    func testTriggerEdgesAndSimultaneousConditions() {
        var phone = RelayMediaFreshness()
        phone.assembled(now: 10)
        phone.rejectedFragment(now: 330_000_010)
        XCTAssertNil(phone.startRecovery(now: 450_000_009))
        XCTAssertEqual(phone.startRecovery(now: 450_000_010), .assemblyStall)
        XCTAssertNil(phone.startRecovery(now: 500_000_000))
        phone.invalidate()
        phone.rejectedFragment(now: 1)
        XCTAssertNil(phone.startRecovery(now: 120_000_000))
        XCTAssertEqual(phone.startRecovery(now: 120_000_001), .staleFragments)
        phone.invalidate()
        for n in 1...3 {
            XCTAssertNil(phone.checkOutput(id: 99, now: UInt64(n)))
            XCTAssertEqual(phone.startRecovery(now: UInt64(n)), n == 3 ? .expiredOutputs : nil)
        }
    }

    func testSlowProbeThenAcceptedEchoIsNotYetAudio() throws {
        var monitor = RelayMediaMonitor(streamID: UUID())
        var phone = RelayMediaFreshness()
        phone.assembled(now: 0)
        monitor.assembled(sequence: 12, now: 0)
        let start: UInt64 = 450_000_000
        monitor.startedRecovery(try XCTUnwrap(phone.startRecovery(now: start)), now: start)
        monitor.endInterval()
        let first = try XCTUnwrap(phone.issueIfDue(now: start))
        let slow = phone.evaluateEcho(first, now: start + 100_000_001)
        XCTAssertEqual(slow, .slow(age: 100_000_001))
        monitor.echo(slow, grantID: first.id, now: start + 100_000_001)
        let second = try XCTUnwrap(phone.issueIfDue(now: start + 150_000_000))
        let accepted = phone.evaluateEcho(second, now: start + 250_000_000)
        XCTAssertEqual(accepted, .accepted(age: 100_000_000))
        monitor.echo(accepted, grantID: second.id, now: start + 250_000_000)
        XCTAssertEqual(phone.evaluateEcho(first, now: start + 260_000_000), .unmatched)
        XCTAssertNil(monitor.report.timings["recoveryToFreshOutput"])
        monitor.assembled(sequence: 39, now: start + 280_000_000)
        monitor.assembled(sequence: 40, now: start + 290_000_000)
        monitor.freshOutput(sequence: 39, grantID: 3, now: start + 310_000_000)
        monitor.freshOutput(sequence: 40, grantID: 3, now: start + 320_000_000)
        let times = monitor.report.timings
        XCTAssertEqual(times["probing"]?.totalNanoseconds, 250_000_000)
        XCTAssertEqual(times["echoToAssembly"]?.totalNanoseconds, 30_000_000)
        XCTAssertEqual(times["echoToFreshOutput"]?.totalNanoseconds, 60_000_000)
        XCTAssertEqual(times["recoveryToFreshOutput"]?.totalNanoseconds, 310_000_000)
        XCTAssertEqual(monitor.report.incidents.compactMap { $0.sequence }, [12, 39])
    }

    func testInterruptedAndSupersededEpisodesNeverCountAsSuccess() {
        var m = RelayMediaMonitor(streamID: UUID())
        m.startedRecovery(.staleFragments, now: 10)
        m.interruptRecovery(now: 25)
        m.interruptRecovery(now: 26)
        m.startedRecovery(.expiredOutputs, now: 30)
        m.echo(.accepted(age: 5), grantID: 1, now: 50)
        m.startedRecovery(.assemblyStall, now: 90)
        m.freshOutput(sequence: 45, grantID: 2, now: 100)
        XCTAssertEqual(m.report.counts["endedWhileProbing"], 1)
        XCTAssertEqual(m.report.counts["endedBeforeFreshOutput"], 1)
        XCTAssertEqual(m.report.timings["unfinishedRecovery"]?.totalNanoseconds, 75)
        XCTAssertNil(m.report.timings["recoveryToFreshOutput"])
    }
}
