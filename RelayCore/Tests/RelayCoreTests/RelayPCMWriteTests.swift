import Foundation
import XCTest
@testable import RelayCore

final class RelayPCMWriteTests: XCTestCase {
    /// Uses a nonzero, unaligned byte offset and values whose bit patterns
    /// distinguish a byte copy from a conversion. Cross physical ring wrap.
    func testExactInterleavedBytesAtEveryWrapAndChannelCount() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        for channels in [1, 2] {
            for frames in [441, 480] {
                let ring = RelayPCMRenderRing(channelCount: channels, framesPerPacket: frames,
                                              targetPackets: 1, maximumPackets: 3)
                var left = [Float](repeating: 0, count: frames), right = left
                var pending = [[UInt32]]()
                for index in 0..<32 {
                    let bits = (0..<(frames * channels)).map { i -> UInt32 in
                        switch i % 11 {
                        case 0: return 0x8000_0000
                        case 1: return 0x7fc0_0001
                        default: return UInt32(i + 1000 * index) &* 2654435761
                        }
                    }
                    var bytes = Data([0xff])
                    bits.withUnsafeBytes { bytes.append(contentsOf: $0) }
                    XCTAssertTrue(ring.write(bytes.dropFirst()))
                    pending.append(bits)
                    guard pending.count == 3 else { continue } // renderer's three-packet minimum
                    let expected = pending.removeFirst()
                    guard ring.render(frameCount: frames, left: &left, right: &right) == frames else {
                        return XCTFail("Unprimed renderer")
                    }
                    for frame in 0..<frames {
                        XCTAssertEqual(left[frame].bitPattern, expected[frame * channels])
                        if channels == 2 { XCTAssertEqual(right[frame].bitPattern, expected[frame * channels + 1]) }
                    }
                }
            }
        }
    }

    /// Compare identical Debug builds on the same host. Only the write is
    /// timed. No wall-clock threshold belongs in the correctness assertions.
    func testProfileStereoWrite() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480, priority: .video)
        let packet = RelayPacket(type: .audio, sequence: 1, payload: Data(count: 3840))
        let output = RelayDeadlinePlayout.Output(packet: packet, concealed: false, retainedPartialFrames: 0)
        var left = [Float](repeating: 0, count: 480), right = left
        for _ in 0..<3 { XCTAssertTrue(ring.write(output)) }
        var samples = [UInt64]()
        for i in 0..<1020 {
            XCTAssertEqual(ring.render(frameCount: 480, left: &left, right: &right), 480)
            let start = DispatchTime.now().uptimeNanoseconds
            let ok = ring.write(output)
            let duration = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertTrue(ok)
            if i >= 20 { samples.append(duration) }
        }
        samples.sort()
        print("Stereo write ns (1,000 samples) p50=\(samples[499]) p95=\(samples[949]) max=\(samples[999])")
    }
}
