import XCTest
@testable import RelayCore

final class RelayPipelineTimingTests: XCTestCase {
    func testInclusiveBucketsAndAggregateDurations() {
        var summary = RelayTimingSummary()
        for value: UInt64 in [0, 1_000_000, 1_000_001, 20_000_000, 500_000_001] {
            summary.record(nanoseconds: value)
        }
        XCTAssertEqual(summary.sampleCount, 5)
        XCTAssertEqual(summary.totalNanoseconds, 522_000_002)
        XCTAssertEqual(summary.maximumNanoseconds, 500_000_001)
        XCTAssertEqual(summary.bucketCounts, [2, 1, 0, 1, 0, 0, 0, 0, 1])
    }

    func testCollectorSeparatesStagesAndResetsAtNewRun() throws {
        let collector = RelayMetricsCollector(endpoint: .macEndpoint)
        collector.recordTiming(.conversion, nanoseconds: 20)
        collector.recordTiming(.captureHandoff, nanoseconds: 100)
        let encoded = try collector.makeReport().jsonData()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(RelayMetricsReport.self, from: encoded)
        XCTAssertEqual(report.snapshot.counters.pipelineTimings?["conversion"]?.maximumNanoseconds, 20)
        XCTAssertEqual(report.snapshot.counters.pipelineTimings?["captureHandoff"]?.maximumNanoseconds, 100)
        collector.beginRun()
        XCTAssertNil(collector.snapshot().counters.pipelineTimings)
    }

    func testOlderReportWithoutTimingsStillDecodes() throws {
        let data = try RelayMetricsCollector(endpoint: .iosEndpoint).makeReport().jsonData()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(RelayMetricsReport.self, from: data)
        XCTAssertNil(report.snapshot.counters.pipelineTimings)
    }

    func testExtremeDurationDoesNotOverflowTotals() {
        var summary = RelayTimingSummary()
        summary.record(nanoseconds: .max)
        summary.record(nanoseconds: 1)
        XCTAssertEqual(summary.totalNanoseconds, .max)
        XCTAssertEqual(summary.sampleCount, 2)
    }
}
