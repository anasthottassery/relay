import XCTest
@testable import RelayCore

final class RelayPCMDeinterleaverTests: XCTestCase {
    func testStereoPreservesLeftRightAndSampleOrder() throws {
        // Independent literal IEEE-754 little-endian bytes: L=1,-1 R=.5,-.5.
        let data = Data([0,0,128,63, 0,0,0,63, 0,0,128,191, 0,0,0,191])
        XCTAssertEqual(RelayPCMDeinterleaver.channels(from: data, channelCount: 2),
                       [[1, -1], [0.5, -0.5]])
    }

    func testMonoAndInvalidFrames() {
        XCTAssertEqual(RelayPCMDeinterleaver.channels(from: Data([0,0,128,63]), channelCount: 1), [[1]])
        XCTAssertNil(RelayPCMDeinterleaver.channels(from: Data([0,0,128,63]), channelCount: 2))
        XCTAssertNil(RelayPCMDeinterleaver.channels(from: Data(), channelCount: 1))
        XCTAssertNil(RelayPCMDeinterleaver.channels(from: Data(repeating: 0, count: 12), channelCount: 3))
    }
}
