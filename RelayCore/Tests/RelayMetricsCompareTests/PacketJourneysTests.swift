import XCTest
@testable import RelayCore
@testable import RelayMetricsCompare

final class PacketJourneysTests: XCTestCase {
    private func pair(_ phone: RelayMediaStreamReport, _ mac: RelayMediaStreamReport) throws -> MediaTimingComparison {
        let p = RelayMetricsCollector(endpoint: .iosEndpoint), m = RelayMetricsCollector(endpoint: .macEndpoint)
        p.publishMediaStream(phone)
        m.publishMediaStream(mac)
        return try MediaTimingComparison(phoneReport: p.makeReport(), macData: m.makeReport().jsonData())
    }

    func testLegacyStreamCannotImplyZeroMisses() throws {
        let report = RelayMediaMonitor(streamID: UUID()).report
        XCTAssertThrowsError(try PacketJourneys(pair(report, report)))
    }

    #if DEBUG
    func testEvidenceSurvivesLateAssemblyAndDoesNotImplyARepair() throws {
        let id = UUID()
        var sender = RelayMediaMonitor(streamID: id, traceDelivery: true)
        sender.traceFragment(sequence: 6, index: 0, count: 2, now: 0)
        sender.traceFragment(sequence: 7, index: 0, count: 2, now: 10_000_000)
        var mac = sender.report, phone = RelayMediaMonitor(streamID: id).report
        var trace = RelayPacketDispatch()
        for seq in UInt32(6)...11 { trace.record(seq, seq == 9 ? .expiredGrant : .completed) }
        mac.packetDispatch = trace
        var t = RelayPacketRecorder()
        for seq in UInt32(7)...12 {
            if seq == 10 || seq == 11 {
                t.fragment(seq, index: 0, count: 2, grant: 3, eligible: seq == 10, probing: false, now: 2_000)
            }
            t.output(seq, concealed: true, retained: seq == 10 ? 240 : 0,
                     expired: false, window: .ordinary, skipped: 0, now: 3_000)
        }
        for index in 0..<2 {
            t.fragment(7, index: index, count: 2, grant: 2, eligible: true, probing: false, now: 4_000)
        }
        t.assembled(7, admission: .late, now: 5_000)
        phone.packetReception = t.snapshot(stopped: false)
        XCTAssertThrowsError(try PacketJourneys(pair(phone, mac)))
        phone.packetReception = t.snapshot(stopped: true)
        let result = try PacketJourneys(pair(phone, mac))
        XCTAssertTrue(result.table.contains("7\tcompleted\t10000\tempty"))
        XCTAssertTrue(result.table.contains("late\t2\tfirstCallbackLate"))
        for item in ["firstCallbackLate", "noCallbackObserved", "withheldOnMac",
                     "partialAtHandoff", "noEligibleFragment", "unknown"] {
            XCTAssertTrue(result.summary.contains(item + "=1"), item)
        }
        XCTAssertTrue(result.summary.contains("Render copies · unknown=6"))
        XCTAssertEqual(result.table.split(separator: "\n").count, 7)
    }

    func testAppliesOnlyTheMatchingRenderOutcomeAndRefusesBadCounts() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let id = UUID()
        var mac = RelayMediaMonitor(streamID: id).report, phone = mac
        var dispatch = RelayPacketDispatch()
        dispatch.record(4, .completed)
        mac.packetDispatch = dispatch
        var t = RelayPacketRecorder()
        t.output(4, concealed: true, retained: 0, expired: false, window: .ordinary, skipped: 0, now: 1)
        t.fragment(4, index: 0, count: 1, grant: 2, eligible: true, probing: false, now: 2)
        t.assembled(4, admission: .late, now: 3)
        let events = RelayRenderRecorder()
        events.wrote(4, start: 0, partial: false, accepted: true)
        events.offered(4, result: .queued, admission: .primary)
        events.rendered(.repair(start: 0, frames: 140))
        phone.packetReception = t.snapshot(stopped: true)
        phone.packetRender = events.snapshot(tail: 480, frames: 480)
        let result = try PacketJourneys(pair(phone, mac))
        XCTAssertTrue(result.table.hasSuffix("queued\ttail\t140\t480\t0\tprimary"))
        phone.packetReception = .init(missedPositionsV1: [], concealed: 1, skipped: 0, truncated: true, stopped: true)
        let partial = try PacketJourneys(pair(phone, mac))
        let fields = try XCTUnwrap(partial.table.split(separator: "\n").last).split(separator: "\t")
        XCTAssertEqual(fields.count, 20)
        XCTAssertEqual(fields[19], "primary")
        XCTAssertEqual(fields[3], "unknown")
        XCTAssertEqual(fields[12], "receiverUncovered")
        XCTAssertEqual(fields[15], "tail")
        XCTAssertTrue(partial.summary.contains("tail=1"))
        XCTAssertFalse(partial.summary.contains("noCallbackObserved"))
        phone.packetReception = .init(missedPositionsV1: [], concealed: 0, skipped: 0, truncated: true, stopped: true)
        XCTAssertThrowsError(try PacketJourneys(pair(phone, mac)))
        phone.packetReception = .init(missedPositionsV1: [], concealed: 2, skipped: 0, truncated: false, stopped: true)
        XCTAssertThrowsError(try PacketJourneys(pair(phone, mac)))
    }
    #endif
}
