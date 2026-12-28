import XCTest
@testable import RelayCore

final class RelayGrantDiagnosticsTests: XCTestCase {
    func testFirstFailureAndExactEligibilityEdges() {
        var grants = RelayCaptureGrants()
        XCTAssertEqual(grants.decision(capturedAt: nil, now: 1), .failure(.missingCapture))
        XCTAssertEqual(grants.decision(capturedAt: 2, now: 1), .failure(.futureCapture))
        XCTAssertEqual(grants.decision(capturedAt: 0, now: 80_000_000), .failure(.expiredCapture))
        XCTAssertEqual(grants.decision(capturedAt: 0, now: 1), .failure(.noGrantYet))
        grants.receive(.init(id: 7), now: 10)
        XCTAssertEqual(grants.decision(capturedAt: 9, now: 10), .failure(.noGrantBeforeCapture))
        XCTAssertEqual(grants.decision(capturedAt: 10, now: 80_000_009), .success(7))
        XCTAssertEqual(grants.decision(capturedAt: 10, now: 80_000_010), .failure(.expiredCapture))
        XCTAssertEqual(grants.decision(capturedAt: 300_000_009, now: 300_000_009), .success(7))
        grants.receive(.init(id: 8), now: 300_000_010)
        XCTAssertEqual(grants.decision(capturedAt: 300_000_009, now: 300_000_010), .failure(.expiredGrant))
        XCTAssertEqual(grants.decision(capturedAt: 300_000_010, now: 300_000_010), .success(8))
        grants.receive(.init(id: 9, probe: true), now: 300_000_011)
        XCTAssertFalse(grants.receive(.init(id: 8), now: 300_000_012))
        XCTAssertEqual(grants.decision(capturedAt: 300_000_013, now: 300_000_013),
                       .failure(.awaitingGrantAfterProbe))
    }

    func testPauseOverlapsReasonsAndDoesNotBridgeIntervals() {
        var m = RelayMediaMonitor(streamID: UUID())
        m.grant(.init(id: 1), now: 0, received: true)
        m.listeningChanged(paused: true)
        for sequence: UInt32 in 12...16 {
            m.rejected(.expiredGrant, sequence: sequence, grantID: 1)
        }
        m.listeningChanged(paused: false)
        m.grant(.init(id: 5), now: 500_000_000, received: true)
        m.rejected(.noGrantBeforeCapture, sequence: 17, grantID: 5)
        m.submitted(sequence: 18, grantID: 5, now: 510_000_000)
        XCTAssertNil(m.report.timings["grantArrivalInterval"])
        XCTAssertEqual(m.report.counts["expiredGrant"], 5)
        XCTAssertEqual(m.report.counts["rejectedWhilePaused"], 5)
        XCTAssertEqual(m.report.counts["noGrantBeforeCapture"], 1)
        XCTAssertEqual(m.report.incidents.compactMap { $0.sequence }, [12, 17, 18])
    }

    func testRegularIntervalsExcludeProbesAndMeasureLocalCompletionSeparately() {
        for received in [false, true] {
            var m = RelayMediaMonitor(streamID: UUID())
            m.grant(.init(id: 1), now: 0, received: received)
            m.grant(.init(id: 3), now: 130_000_000, received: received)
            m.grant(.init(id: 4, probe: true), now: 190_000_000, received: received)
            m.grant(.init(id: 5), now: 500_000_000, received: received)
            m.grantCompleted(issued: 500_000_000, now: 506_000_000)
            let interval = received ? "grantArrivalInterval" : "grantIssueInterval"
            XCTAssertEqual(m.report.timings[interval]?.sampleCount, 1)
            XCTAssertEqual(m.report.timings[interval]?.maximumNanoseconds, 130_000_000)
            XCTAssertEqual(m.report.timings["grantLocalCompletion"]?.maximumNanoseconds, 6_000_000)
            XCTAssertEqual(m.report.incidents.map { $0.grantID }, [3])
            XCTAssertEqual(m.report.counts["grantIDJumps"], received ? 1 : nil)
        }
    }
}
