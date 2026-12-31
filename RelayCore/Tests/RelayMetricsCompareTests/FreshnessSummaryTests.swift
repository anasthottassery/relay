import XCTest
@testable import RelayCore
@testable import RelayMetricsCompare

final class FreshnessSummaryTests: XCTestCase {
    private let id = UUID()
    private let ms: UInt64 = 1_000_000

    private func summary(_ phone: RelayMediaMonitor, _ sender: RelayMediaMonitor? = nil) throws -> String {
        let p = RelayMetricsCollector(endpoint: .iosEndpoint)
        let m = RelayMetricsCollector(endpoint: .macEndpoint)
        p.publishMediaStream(phone.report)
        m.publishMediaStream((sender ?? RelayMediaMonitor(streamID: id)).report)
        return try MediaTimingComparison(phoneReport: p.makeReport(),
                                         macData: m.makeReport().jsonData()).freshnessSummary()
    }

    func testLegacyReportAndPauseSubset() throws {
        var m = RelayMediaMonitor(streamID: id)
        m.rejected(.noGrantBeforeCapture, sequence: 10, grantID: 5)
        m.listeningChanged(paused: true)
        m.rejected(.expiredGrant, sequence: 11, grantID: 5)
        let result = try summary(RelayMediaMonitor(streamID: id), m)
        XCTAssertTrue(result.contains("withheld 2 · 1 during observed pause · 1 outside pause"))
        XCTAssertTrue(result.contains("No ordinary return windows recorded"))
        XCTAssertFalse(result.contains("Probe phase totals"))
    }

    func testComputesOnlyCompleteProbeCohorts() throws {
        var p = RelayMediaMonitor(streamID: id)
        p.startedRecovery(.expiredOutputs, now: 0)
        p.echo(.accepted(age: 3 * ms), grantID: 2, now: 40 * ms)
        p.assembled(sequence: 5, now: 55 * ms)
        p.freshOutput(sequence: 5, grantID: 3, now: 85 * ms)
        let complete = try summary(p)
        XCTAssertTrue(complete.contains("waiting 40.000 · echo to assembly 15.000 · assembly to source 30.000 · total 85.000"))
        p.startedRecovery(.staleFragments, now: 100 * ms)
        p.echo(.accepted(age: 5 * ms), grantID: 4, now: 120 * ms)
        p.interruptRecovery(now: 125 * ms)
        let partial = try summary(p)
        XCTAssertTrue(partial.contains("interrupted 1"))
        XCTAssertTrue(partial.contains("phase split unavailable"))
        XCTAssertFalse(partial.contains("Probe phase totals"))
    }

    func testRefusesImpossiblePauseAndReturnCounts() {
        var mac = RelayMediaMonitor(streamID: id)
        mac.count("rejectedWhilePaused")
        XCTAssertThrowsError(try summary(RelayMediaMonitor(streamID: id), mac))
        var phone = RelayMediaMonitor(streamID: id)
        phone.count("gapReturnStarted")
        XCTAssertThrowsError(try summary(phone))
        phone.count("fragmentGap")
        phone.record("gapReturnToSource", 0)
        XCTAssertThrowsError(try summary(phone))
    }

    #if DEBUG
    func testTwentyMillisecondEdgeAndFullPhaseSubset() throws {
        var p = RelayMediaMonitor(streamID: id, traceDelivery: true)
        p.fragment(sequence: 1, grantID: 1, now: 0)
        p.fragment(sequence: 2, grantID: 2, now: 130 * ms)
        p.checkedFragment(eligible: true, now: 130 * ms)
        p.assembled(sequence: 2, now: 132 * ms)
        p.freshOutput(sequence: 2, grantID: 2, now: 150 * ms)
        p.fragment(sequence: 3, grantID: 3, now: 300 * ms)
        p.checkedFragment(eligible: false, now: 300 * ms)
        p.freshOutput(sequence: 3, grantID: 4, now: 320 * ms + 1)
        let result = try summary(p)
        XCTAssertTrue(result.contains("Source within 20 ms · 1 of 2 completed"))
        XCTAssertTrue(result.contains("first ineligible 1"))
        XCTAssertTrue(result.contains("measured assembly path 1"))
        XCTAssertTrue(result.contains("gapAssemblyToSource 18.000"))
    }
    #endif
}
