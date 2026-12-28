import XCTest
import RelayCore
@testable import RelayMetricsCompare

final class MediaTimingComparisonTests: XCTestCase {
    private let stream = UUID()

    private func report(_ endpoint: RelayMetricsEndpoint, id: UUID) -> RelayMetricsReport {
        var m = RelayMediaMonitor(streamID: id)
        if endpoint == .macEndpoint {
            m.submitted(sequence: 10, grantID: 1, now: 0)
            m.submitted(sequence: 25, grantID: 4, now: 150_000_000)
        } else {
            m.fragment(sequence: 10, grantID: 1, now: 7_000_000_000)
            m.fragment(sequence: 25, grantID: 4, now: 7_150_000_000)
        }
        let collector = RelayMetricsCollector(endpoint: endpoint)
        collector.publishMediaStream(m.report)
        return collector.makeReport()
    }

    func testPairsAcrossClocksAndRejectsWrongStreamOrEndpoint() throws {
        let phone = report(.iosEndpoint, id: stream)
        let mac = try report(.macEndpoint, id: stream).jsonData()
        let paired = try MediaTimingComparison(phoneReport: phone, macData: mac)
        XCTAssertTrue(paired.summary.contains("Same returning sequence as submissionGap: 1"))
        XCTAssertThrowsError(try MediaTimingComparison(phoneReport: phone, macData: phone.jsonData()))
        XCTAssertThrowsError(try MediaTimingComparison(phoneReport: report(.iosEndpoint, id: UUID()), macData: mac))
    }

    func testMacLogRejectsIncompleteOrConflictingChunks() throws {
        let phone = report(.iosEndpoint, id: stream)
        let mac = try XCTUnwrap(report(.macEndpoint, id: stream).snapshot.counters.lastMediaStream)
        let json = String(decoding: try JSONEncoder().encode(mac), as: UTF8.self)
        func chunk(_ index: Int, _ text: String) throws -> Data {
            let message = "Media diagnostics \(stream.uuidString) \(index)/2 \(text)"
            return try JSONEncoder().encode(["eventMessage": message]) + Data([10])
        }
        let first = try chunk(1, String(json.prefix(60)))
        let last = try chunk(2, String(json.dropFirst(60)))
        let log = last + first + Data("{\"count\":2}\n".utf8)
        XCTAssertEqual(try MediaTimingComparison(phoneReport: phone, macData: log).mac, mac)
        XCTAssertThrowsError(try MediaTimingComparison(phoneReport: phone, macData: first))
        let conflict = try chunk(1, "incorrect")
        XCTAssertThrowsError(try MediaTimingComparison(phoneReport: phone, macData: log + conflict))
    }
}
