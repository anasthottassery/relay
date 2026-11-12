import XCTest
@testable import RelayCore

final class RelayPlaybackSchedulingBudgetTests: XCTestCase {
    func testLargeRenderQuantumCannotBeStarvedByFortyMillisecondTarget() {
        // Regression: 4 x 480 scheduled frames cannot fill a 2,048-frame render.
        let target = budget(duration: 2048.0 / 48_000)
        XCTAssertGreaterThan(target, 2048)
        XCTAssertGreaterThanOrEqual(target - 2048, 2 * 480)
        XCTAssertEqual(target % 480, 0)
        XCTAssertLessThanOrEqual(target, 5760)
    }

    func testSmallQuantumPreservesExistingLatencyAndLargeQuantumStaysBounded() {
        XCTAssertEqual(budget(duration: 256.0 / 48_000), 1920)
        XCTAssertGreaterThan(budget(duration: 4096.0 / 44_100), 4096)
        XCTAssertEqual(budget(duration: 1), 5760)
        XCTAssertEqual(budget(duration: Double.greatestFiniteMagnitude), 5760)
        XCTAssertEqual(budget(duration: .nan), 1920)
        XCTAssertEqual(budget(duration: -1), 1920)
    }

    func testHardwareDurationIsConvertedToWireRate() {
        let target = RelayPlaybackSchedulingBudget.targetFrames(
            ioBufferDuration: 2048.0 / 48_000, wireSampleRate: 44_100,
            framesPerPacket: 441, baseTargetFrames: 1764, maximumFrames: 5292)
        XCTAssertEqual(target, 7 * 441)
    }

    private func budget(duration: Double) -> Int {
        RelayPlaybackSchedulingBudget.targetFrames(ioBufferDuration: duration,
            wireSampleRate: 48_000, framesPerPacket: 480,
            baseTargetFrames: 1920, maximumFrames: 5760)
    }
}
