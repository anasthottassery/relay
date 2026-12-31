import Foundation
import XCTest
@testable import RelayCore

final class RelayDeliveryTraceTests: XCTestCase {
    func testTraceIsOptionalAndKeepsLocalSpacingAcrossWrapAndReset() throws {
        let id = UUID()
        var off = RelayMediaMonitor(streamID: id)
        off.traceFragment(sequence: 0, index: 0, count: 1, now: 2)
        let old = try JSONEncoder().encode(off.report)
        XCTAssertNil(try JSONDecoder().decode(RelayMediaStreamReport.self, from: old).deliveryTrace)

        var m = RelayMediaMonitor(streamID: id, traceDelivery: true)
        m.grant(RelayMediaGrant(id: 1), now: 9_000_000_000, received: false)
        m.traceFragment(sequence: .max, index: 1, count: 2, now: 9_001_234_567)
        m.endInterval()
        m.traceFragment(sequence: 0, index: 0, count: 4, now: 9_200_000_000)
        let decoded = try JSONDecoder().decode(RelayMediaStreamReport.self, from: JSONEncoder().encode(m.report))
        XCTAssertEqual(decoded, m.report)
        let rows = try XCTUnwrap(decoded.deliveryTrace).events
        XCTAssertEqual(rows.map(\.microseconds), [0, 1234, 200000])
        XCTAssertEqual(rows.map(\.id), [1, .max, 0])
        XCTAssertEqual(rows.map(\.interval), [0, 0, 1])
        XCTAssertEqual(rows.map(\.isGrant), [true, false, false])
        XCTAssertEqual(rows.map(\.index), [0, 1, 0])
    }

    func testCapPreservesPrefixAndSubsequentCounters() throws {
        var m = RelayMediaMonitor(streamID: UUID(), traceDelivery: true)
        for i in 0...RelayDeliveryTrace.limit {
            m.traceFragment(sequence: UInt32(i), index: 0, count: 2, now: UInt64(i) * 10_000_000)
        }
        m.fragment(sequence: 1, grantID: nil, now: 0)
        m.fragment(sequence: 2, grantID: nil, now: 120_000_000)
        XCTAssertEqual(m.report.counts["fragmentGap"], 1)
        let trace = try XCTUnwrap(m.report.deliveryTrace)
        XCTAssertTrue(trace.truncated)
        XCTAssertEqual(trace.events.count, RelayDeliveryTrace.limit)
        XCTAssertEqual(trace.events.first?.id, 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(m.report)
        XCTAssertLessThan(data.count, 220 * 640)
        XCTAssertEqual(try JSONDecoder().decode(RelayMediaStreamReport.self, from: data), m.report)
    }

    func testBadRowsAndOverflowCannotProduceFalseGaps() throws {
        var trace = RelayDeliveryTrace()
        trace.append(elapsed: .max, id: 1, interval: 0, index: 0, count: 2)
        XCTAssertTrue(trace.truncated)
        XCTAssertTrue(trace.events.isEmpty)
        for bytes in [Data([0]), Data(repeating: 0, count: 12), Data(repeating: 1, count: 12 * 8193)] {
            let json = try JSONSerialization.data(withJSONObject: ["rowsV1": bytes.base64EncodedString(), "truncated": false])
            XCTAssertThrowsError(try JSONDecoder().decode(RelayDeliveryTrace.self, from: json))
        }
    }
}
