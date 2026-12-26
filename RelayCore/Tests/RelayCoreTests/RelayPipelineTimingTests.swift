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

    func testHandoffKeepsQueueWriteAndObservationDistributionsIndependent() throws {
        let metrics = RelayMetricsCollector(endpoint: .iosEndpoint)
        metrics.recordPlaybackHandoff(queueWait: 2_000_000, pcmWrite: 80_000, total: 2_100_000)
        let first = metrics.snapshot()
        metrics.recordTiming(.audioPlaybackObservation, nanoseconds: 103_000_000)
        metrics.recordPlaybackHandoff(queueWait: 50, pcmWrite: 100_000, total: 120_000)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(RelayMetricsReport.self, from: metrics.makeReport().jsonData())
        let times = try XCTUnwrap(report.snapshot.counters.pipelineTimings)
        XCTAssertEqual(times["audioPlaybackQueueWait"]?.maximumNanoseconds, 2_000_000)
        XCTAssertEqual(times["audioPlaybackPCMWrite"]?.totalNanoseconds, 180_000)
        XCTAssertEqual(times["audioPlaybackEnqueue"]?.sampleCount, 2)
        XCTAssertEqual(times["audioPlaybackObservation"]?.bucketCounts[6], 1)
        XCTAssertEqual(first.counters.pipelineTimings?["audioPlaybackEnqueue"]?.sampleCount, 1)
        metrics.beginRun()
        XCTAssertNil(metrics.snapshot().counters.pipelineTimings)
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
