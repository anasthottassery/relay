import XCTest
@testable import RelayCore
@testable import RelayMetricsCompare

final class VideoComparisonTests: XCTestCase {
    private func trial(_ index: Int, repairs: UInt64 = 1, tails: UInt64 = 0, updates: [String: String] = [:]) -> RelayMetricsReport {
        let metrics = RelayMetricsCollector(endpoint: .iosEndpoint)
        for _ in 0..<200 { metrics.recordTiming(.audioPlaybackEnqueue, nanoseconds: 1) }
        metrics.recordMediaEvent(.concealedPackets, count: 14)
        metrics.recordMediaEvent(.renderedFrames, count: 95_040)
        metrics.recordMediaEvent(.repairedWholePackets, count: repairs)
        metrics.recordMediaEvent(.repairedPartialPackets, count: 2)
        metrics.recordMediaEvent(.repairedTailPackets, count: tails)
        metrics.recordMediaEvent(.continuationSlotsQueued, count: 6)
        metrics.recordPlaybackUnderrun()
        let snapshot = RelayMetricsSnapshot(runID: UUID(), endpoint: .iosEndpoint,
            startedAt: Date(timeIntervalSince1970: Double(index * 100)), durationSeconds: 2,
            counters: metrics.snapshot().counters)
        let context = [
            "implementationID": ["B", "A", "A", "B"][index], "peerSessionID": UUID().uuidString,
            "activePlayoutIntervals": "1", "playbackPriority": "video", "osVersion": "test",
            "iosReceiveAudioFormat": "stereo", "mediaTransport": "UDP", "mediaFreshness": "V2",
            "mediaGrantLimitMilliseconds": "400", "mediaServiceClass": "interactiveVideo",
            "sessionOutputType": "Headphones", "sessionIOBufferMilliseconds": "5.0",
            "deadlineInitialTargetMilliseconds": "30", "deadlineMaximumTargetMilliseconds": "100",
            "renderFirstPrimeFrames": "1440", "streamPlayoutPackets": "200", "streamConcealedPackets": "14",
            "partialPlayoutPackets": "4", "postWarmupPlayoutPackets": "100", "postWarmupWholeRuns6Plus": "1"
        ].merging(updates) { _, new in new }
        return RelayMetricsReport(schemaVersion: 1, context: context, snapshot: snapshot)
    }

    func testTailsMoveWholeToPartialAndPredictionsNeverCountAsSource() throws {
        let result = try VideoComparison([trial(0, tails: 3), trial(1), trial(2), trial(3)])
        XCTAssertEqual(result.trials[0].rates, [300, 250, 50, 0, 100])
        XCTAssertEqual(result.trials[1].rates, [450, 100, 50, 0, 100])
        XCTAssertThrowsError(try VideoComparison([trial(0, tails: 10), trial(1), trial(2), trial(3)]))
    }

    func testBothPairsUseBMinusAAndOnlyBurstRateExcludesWarmup() throws {
        let result = try VideoComparison([trial(0), trial(1, repairs: 2), trial(2), trial(3, repairs: 3)])
        XCTAssertEqual(result.trials[0].rates, [450, 100, 50, 0, 100])
        XCTAssertEqual(result.deltas, [[50, 0, 0, 0, 0], [-100, 0, 0, 0, 0]])
    }

    func testRejectsRepeatedOrReorderedSessionsAndWrongBuilds() {
        let b = trial(0)
        XCTAssertThrowsError(try VideoComparison([b, trial(1), trial(2), b]))
        XCTAssertThrowsError(try VideoComparison([b, trial(2), trial(1), trial(3)]))
        XCTAssertThrowsError(try VideoComparison([b, trial(1), trial(2), trial(3, updates: ["implementationID": "A"])]))
        let sameSession = trial(3, updates: ["peerSessionID": b.context["peerSessionID"]!])
        XCTAssertThrowsError(try VideoComparison([b, trial(1), trial(2), sameSession]))
    }

    func testReceiverComparisonHoldsWireLoadConstantAcrossDecodedFloat32Streams() {
        let compact = (0..<4).map { trial($0, updates: ["mediaWirePCM": "s16le"]) }
        let full = trial(1, updates: ["mediaWirePCM": "f32le"])
        XCTAssertNoThrow(try VideoComparison(compact))
        XCTAssertNoThrow(try VideoComparison([trial(0), full, trial(2), trial(3)]))
        XCTAssertThrowsError(try VideoComparison([compact[0], full, compact[2], compact[3]]))
        XCTAssertThrowsError(try VideoComparison([compact[0], trial(1), compact[2], compact[3]]))
        let unknown = (0..<4).map { trial($0, updates: ["mediaWirePCM": "other"]) }
        XCTAssertThrowsError(try VideoComparison(unknown))
    }

    func testRejectsMixedConditionsAndImpossibleCounts() {
        for (key, value) in ["sessionOutputType": "Speaker", "channelCopy": "enabled", "deadlineInitialTargetMilliseconds": "80",
                             "streamPlayoutPackets": "0", "activePlayoutIntervals": "2",
                             "postWarmupPlayoutPackets": "0", "partialPlayoutPackets": "15"] {
            XCTAssertThrowsError(try VideoComparison([trial(0), trial(1), trial(2), trial(3, updates: [key: value])]), key)
        }
        XCTAssertThrowsError(try VideoComparison([trial(0), trial(1), trial(2), trial(3, repairs: 11)]))
    }
}
