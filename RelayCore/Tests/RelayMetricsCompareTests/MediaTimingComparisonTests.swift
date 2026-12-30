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

    private func delivery(_ phone: RelayMediaMonitor, _ mac: RelayMediaMonitor) throws -> String {
        let receiver = RelayMetricsCollector(endpoint: .iosEndpoint)
        let sender = RelayMetricsCollector(endpoint: .macEndpoint)
        receiver.publishMediaStream(phone.report)
        sender.publishMediaStream(mac.report)
        return try MediaTimingComparison(phoneReport: receiver.makeReport(),
                                         macData: sender.makeReport().jsonData()).summary
    }

    func testGrantSpacingUsesSeparateClocksAndInclusiveBuckets() throws {
        var phone = RelayMediaMonitor(streamID: stream)
        var mac = RelayMediaMonitor(streamID: stream)
        let arrivals: [UInt64] = [0, 100_000_000, 100_000_001, 1_000_000]
        var now: UInt64 = 0
        for (index, elapsed) in arrivals.enumerated() {
            now += elapsed
            let grant = RelayMediaGrant(id: UInt64(index + 1))
            phone.grant(grant, now: 9_000_000_000 + UInt64(index) * 50_000_000, received: false)
            mac.grant(grant, now: now, received: true)
        }
        let result = try delivery(phone, mac)
        XCTAssertTrue(result.contains("iPhone grant issues · 3 intervals, 0 <=1 ms, 0 >100 ms"))
        XCTAssertTrue(result.contains("Mac grant arrivals · 3 intervals, 1 <=1 ms, 1 >100 ms"))
        XCTAssertTrue(result.contains("Mac PCM submissions · unavailable"))
    }

    func testFullGapCoverageSurvivesIncidentCapAndPause() throws {
        var phone = RelayMediaMonitor(streamID: stream)
        let mac = RelayMediaMonitor(streamID: stream)
        phone.fragment(sequence: 0, grantID: nil, now: 0)
        for i in 1...130 {
            let start = UInt64(i - 1) * 120_000_000
            if i <= 128 {
                for tick in 1...5 { phone.tick(now: start + UInt64(tick) * 20_000_000) }
            }
            phone.fragment(sequence: UInt32(i), grantID: nil, now: start + 120_000_000)
        }
        phone.endInterval()
        phone.fragment(sequence: 131, grantID: nil, now: 20_000_000_000)
        let result = try delivery(phone, mac)
        XCTAssertTrue(result.contains("iPhone active fragment gaps >100 ms · 130"))
        XCTAssertTrue(result.contains("Longest tick-free span per gap · 130 intervals, 0 <=1 ms, 2 >20 ms"))
        XCTAssertTrue(result.contains("Retained fragment gaps over 100 ms: 128"))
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
