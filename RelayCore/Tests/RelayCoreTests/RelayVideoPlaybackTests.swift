import XCTest
@testable import RelayCore

final class RelayVideoPlaybackTests: XCTestCase {
    func testLegacyOffersKeepTheOriginalPolicy() {
        XCTAssertEqual(RelayPlaybackPriority.video.resolved(usesMediaGrants: false), .continuity)
        XCTAssertEqual(RelayPlaybackPriority.continuity.resolved(usesMediaGrants: true), .continuity)
        XCTAssertEqual(RelayPlaybackPriority.video.resolved(usesMediaGrants: true), .video)
        var summary = RelayPlayoutDiagnostics(priority: .video)
        summary.arrival(now: 0, targetPackets: 3)
        XCTAssertEqual(summary.context["deadlinePeakTargetMilliseconds"], "30")
        summary.arrival(now: 900_000_000, targetPackets: 10)
        summary.output(now: 1_050_000_000, sequence: 1, concealed: true, targetPackets: 10)
        XCTAssertEqual(summary.context["postWarmupConcealedAtMaxTarget"], "1")
        XCTAssertEqual(summary.context["deadlinePeakTargetMilliseconds"], "100")
    }

    func testVideoDeadlineFallsBackAfterAnIsolatedBurst() {
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 4, reclaimDelay: true, priority: .video)
        var nextPacket = 0, peak = 0, missing = 0, lastAge = 0
        for ms in stride(from: 0, through: 30_000, by: 5) {
            let now = UInt64(ms) * 1_000_000
            if !(1_000..<1_260).contains(ms) {
                while nextPacket <= ms / 10 {
                    let packet = RelayPacket(type: .audio, sequence: UInt32(nextPacket), payload: Data(count: 4))
                    _ = playout.insert(packet, now: now)
                    nextPacket += 1
                }
            }
            peak = max(peak, playout.targetPackets)
            while let out = playout.pop(now: now) {
                if ms > 2_000, out.concealed { missing += 1 }
                lastAge = ms - Int(out.packet.sequence) * 10
            }
        }
        XCTAssertEqual(peak, 10)
        XCTAssertEqual(playout.targetPackets, 3)
        XCTAssertEqual(missing, 0)
        XCTAssertLessThanOrEqual(lastAge, 45)
    }
}
