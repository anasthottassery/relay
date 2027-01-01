import XCTest
@testable import RelayCore

final class RelayMediaMonitorTests: XCTestCase {
    #if DEBUG
    func testGrantReceiveTimingDoesNotBridgeProbesPausesOrInvalidSamples() {
        var m = RelayMediaMonitor(streamID: UUID())
        m.grantReceiveCycle(requested: 0, callback: 12, ordinary: true)
        m.grantReceiveCycle(requested: 20, callback: 200, ordinary: true)
        m.grantReceiveCycle(requested: 220, callback: 300, ordinary: false)
        m.grantReceiveCycle(requested: 350, callback: 400, ordinary: true)
        m.listeningChanged(paused: true)
        m.grantReceiveCycle(requested: 410, callback: 500, ordinary: true)
        m.listeningChanged(paused: false)
        m.grantReceiveCycle(requested: 550, callback: 600, ordinary: true)
        m.grantReceiveCycle(requested: 810, callback: 800, ordinary: true)
        m.grantReceiveCycle(requested: 850, callback: 900, ordinary: true)
        XCTAssertEqual(m.report.timings["grantCallbackToRequest"]?.sampleCount, 1)
        XCTAssertEqual(m.report.timings["grantCallbackToRequest"]?.totalNanoseconds, 8)
        XCTAssertEqual(m.report.timings["grantRequestToCallback"]?.totalNanoseconds, 180)
    }
    #endif

    func testReceiveCycleSeparatesRearmAndPendingAcrossStrictGapBoundary() {
        var m = RelayMediaMonitor(streamID: UUID())
        m.receiveCycle(previous: nil, requested: 0, callback: 999_000_000)
        m.receiveCycle(previous: 20, requested: 10, callback: 40)
        m.receiveCycle(previous: 10, requested: 40, callback: 20)
        m.receiveCycle(previous: 10, requested: 40, callback: 100_000_010)
        XCTAssertNil(m.report.timings["gapRequestToCallback"])
        m.receiveCycle(previous: 0, requested: 200_000, callback: 130_000_000)
        m.receiveCycle(previous: 0, requested: 125_000_000, callback: 130_000_000)
        XCTAssertEqual(m.report.timings["requestToCallback"]?.sampleCount, 3)
        XCTAssertEqual(m.report.timings["callbackToRequest"]?.sampleCount, 3)
        XCTAssertEqual(m.report.timings["gapCallbackToRequest"]?.sampleCount, 2)
        XCTAssertEqual(m.report.timings["gapCallbackToRequest"]?.totalNanoseconds, 125_200_000)
        XCTAssertEqual(m.report.timings["gapRequestToCallback"]?.totalNanoseconds, 134_800_000)
    }

    func testSameCallbackGapWithAndWithoutTimerProgress() throws {
        var active = RelayMediaMonitor(streamID: UUID())
        active.fragment(sequence: 10, grantID: 1, now: 0)
        for tick in 1...23 { active.tick(now: UInt64(tick) * 5_000_000) }
        active.fragment(sequence: 22, grantID: 3, now: 120_000_000)
        let gap = try XCTUnwrap(active.report.incidents.first)
        XCTAssertEqual(gap.longestTickGapNS, 5_000_000)
        XCTAssertEqual(gap.durationNS, 120_000_000)
        XCTAssertEqual(gap.sequence, 22)
        XCTAssertEqual(gap.grantID, 3)
        var stalled = RelayMediaMonitor(streamID: UUID())
        stalled.tick(now: 0)
        stalled.fragment(sequence: 10, grantID: 1, now: 1)
        stalled.fragment(sequence: 22, grantID: 3, now: 120_000_001)
        XCTAssertEqual(stalled.report.incidents.first?.longestTickGapNS, gap.durationNS)
        // A timer firing just before the next fragment cannot hide an earlier stall.
        stalled.tick(now: 230_000_001)
        stalled.fragment(sequence: 34, grantID: 5, now: 240_000_001)
        XCTAssertEqual(stalled.report.incidents.last?.longestTickGapNS, 110_000_000)
    }

    func testPauseAndClockRegressionCannotProduceHugeIntervals() {
        var m = RelayMediaMonitor(streamID: UUID())
        for now: UInt64 in [5, 4, 100_000_004] {
            m.tick(now: now)
            m.fragment(sequence: 2, grantID: nil, now: now)
            m.submitted(sequence: 2, grantID: nil, now: now)
        }
        m.endInterval()
        m.tick(now: 5_000_000_000)
        m.fragment(sequence: 3, grantID: nil, now: 5_000_000_000)
        m.submitted(sequence: 3, grantID: nil, now: 5_000_000_000)
        XCTAssertTrue(m.report.incidents.isEmpty)
        XCTAssertEqual(m.report.timings["receiverTickInterval"]?.sampleCount, 1)
        XCTAssertEqual(m.report.timings["submissionInterval"]?.maximumNanoseconds, 100_000_000)
    }

    func testEmptyBurstStartingAtWrapAndBoundedReportRoundTrip() throws {
        var m = RelayMediaMonitor(streamID: UUID())
        for i in 0..<20 { m.output(sequence: (UInt32.max - 2) &+ UInt32(i), empty: true) }
        XCTAssertEqual(m.report.counts["emptyRun"], 1)
        XCTAssertEqual(m.report.incidents.first?.sequence, UInt32.max - 2)
        for i in 0..<200 { m.completed(sequence: UInt32(i), submittedAt: 0, now: 110_000_000) }
        XCTAssertEqual(m.report.incidents.count, 128)
        XCTAssertEqual(m.report.omittedIncidents, 73)
        XCTAssertEqual(m.report.timings["localSendCompletion"]?.sampleCount, 200)
        let collector = RelayMetricsCollector(endpoint: .iosEndpoint)
        collector.publishMediaStream(m.report)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let copy = try decoder.decode(RelayMetricsReport.self, from: collector.makeReport().jsonData())
        XCTAssertEqual(copy.snapshot.counters.lastMediaStream, m.report)
        collector.beginRun()
        XCTAssertNil(collector.snapshot().counters.lastMediaStream)
    }

    func testCaptureAndQueueAgesHaveDifferentOrigins() throws {
        var queue = RelayMediaSendQueue()
        var m = RelayMediaMonitor(streamID: UUID())
        let packet = RelayPacket(type: .audio, sequence: 12, payload: Data([1]), capturedAt: 4)
        XCTAssertEqual(queue.enqueue([packet], now: 10), 0)
        let pending = try XCTUnwrap(queue.nextTimedSubmission())
        m.dequeued(enqueuedAt: pending.enqueuedAt, capturedAt: pending.packet.capturedAt, now: 20)
        XCTAssertEqual(m.report.timings["queueWait"]?.maximumNanoseconds, 10)
        XCTAssertEqual(m.report.timings["captureToDequeue"]?.maximumNanoseconds, 16)
        queue.complete(pending.token)
    }
}
