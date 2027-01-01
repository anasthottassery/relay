import XCTest
@testable import RelayCore

final class RelayAudioSessionHistoryTests: XCTestCase {
    typealias History = RelayAudioSessionHistory

    func testAcceptedPreferenceCanDifferFromObservedIOAndRevert() {
        let a = History.Sample(outputType: "Headphones", rate: 48_000, preferred: 0.005,
                               actual: 0.020, latency: 0.0046875)
        let b = History.Sample(outputType: "Speaker", rate: 44_100, preferred: 0.005,
                               actual: 0.005, latency: 0.019)
        var item = History.Activation(preference: .accepted, requestedSeconds: 0.005)
        for sample in [a, a, b, a] { item.observe(sample) }
        item.finish(maximumQuantumFrames: 960, primeFrames: 1920)
        XCTAssertEqual(item.requestedUS, 5000)
        XCTAssertEqual(item.first?.actualUS, 20_000)
        XCTAssertEqual(item.last, item.first)
        XCTAssertEqual(item.samples, 4)
        XCTAssertEqual(item.durationChanges, 2)
        XCTAssertEqual(item.outputChanges, 2)
        XCTAssertEqual(item.rateChanges, 2)
        XCTAssertEqual(item.maximumQuantumFrames, 960)
        XCTAssertEqual(item.primeFrames, 1920)
    }

    func testInvalidReadingsAndOldReportsStayDecodable() throws {
        let sample = History.Sample(outputType: "unknown", rate: .infinity, preferred: .nan,
                                    actual: -1, latency: .greatestFiniteMagnitude)
        XCTAssertNil(sample.actualUS)
        XCTAssertNil(sample.preferredUS)
        XCTAssertNil(sample.sampleRateHz)
        XCTAssertNil(sample.outputLatencyUS)
        let data = try JSONEncoder().encode(RelayMediaMonitor(streamID: UUID()).report)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("audioSessions"))
        XCTAssertNil(try JSONDecoder().decode(RelayMediaStreamReport.self, from: data).audioSessions)
    }

    #if DEBUG
    func testRetiredSessionsSurviveRepublishAndRemainBoundedToOneStreamAndRun() throws {
        let collector = RelayMetricsCollector(endpoint: .iosEndpoint)
        let id = UUID(), other = UUID()
        let report = RelayMediaMonitor(streamID: id).report
        func record(_ outcome: History.Preference, _ stream: UUID) {
            collector.recordStoppedSession(.init(preference: outcome, requestedSeconds: 0.005), streamID: stream)
        }
        record(.rejected, id)
        collector.publishMediaStream(report)
        record(.sharedLease, id)
        collector.publishMediaStream(report)
        let saved = try XCTUnwrap(collector.snapshot().counters.lastMediaStream)
        XCTAssertEqual(saved.audioSessions?.activations.map(\.preference), [.rejected, .sharedLease])
        let json = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(RelayMediaStreamReport.self, from: json), saved)
        for _ in 0..<History.limit { record(.accepted, id) }
        XCTAssertEqual(collector.snapshot().counters.lastMediaStream?.audioSessions?.omitted, 2)
        record(.accepted, other)
        XCTAssertEqual(collector.snapshot().counters.lastMediaStream?.audioSessions?.omitted, 2)
        let next = RelayMediaMonitor(streamID: other).report
        collector.publishMediaStream(next)
        XCTAssertEqual(collector.snapshot().counters.lastMediaStream?.audioSessions?.activations.count, 1)
        collector.beginRun()
        collector.publishMediaStream(next)
        XCTAssertNil(collector.snapshot().counters.lastMediaStream?.audioSessions)
    }
    #endif
}
