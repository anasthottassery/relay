import XCTest
@testable import RelayCore

final class RelayPCMRenderRingTests: XCTestCase {
    func testDiscardReprimesAndKeepsNewWritesBeforeNextCallback() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        for corrected in [false, true] {
            let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, correctClockDrift: corrected)
            func write(_ value: Float, packets: Int) {
                let bytes = [Float](repeating: value, count: 480).withUnsafeBytes { Data($0) }
                for _ in 0..<packets { XCTAssertTrue(ring.write(bytes)) }
            }
            var output = [Float](repeating: 0, count: 480)
            write(-1, packets: 6)
            XCTAssertEqual(ring.render(frameCount: 480, left: &output), 480)
            ring.requestDiscard()
            write(0.5, packets: 1)
            XCTAssertEqual(ring.render(frameCount: 480, left: &output), 0)
            XCTAssertTrue(output.allSatisfy { $0 == 0 })
            XCTAssertEqual(ring.snapshot().queuedFrames, 480)
            write(0.5, packets: 5)
            XCTAssertEqual(ring.render(frameCount: 480, left: &output), 480)
            XCTAssertTrue(output.allSatisfy { abs($0 - 0.5) < 0.0001 })
            XCTAssertEqual(ring.snapshot().underruns, 0)
        }
    }

    func testConcurrentProducerAndRenderConsumerPreserveSamples() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480)
        let finished = DispatchSemaphore(value: 0)
        let result = RenderTestResult()
        let totalFrames = 480 * 1000
        DispatchQueue.global(qos: .userInitiated).async {
            let output = UnsafeMutablePointer<Float>.allocate(capacity: 480)
            defer { output.deallocate(); finished.signal() }
            var consumed = 0
            let timeout = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
            while consumed < totalFrames, DispatchTime.now().uptimeNanoseconds < timeout {
                let count = ring.render(frameCount: 480, left: output)
                if count == 0 { Thread.sleep(forTimeInterval: 0.0001); continue }
                for frame in 0..<min(count, totalFrames - consumed) {
                    if output[frame] != Float(consumed + frame) { result.fail() }
                }
                consumed += count
            }
            if consumed < totalFrames { result.fail() }
        }
        let timeout = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
        // Trailing padding lets the last partial prebuffer drain after a genuine
        // test-thread scheduling stall; it is not part of the verified payload.
        for packet in 0..<1004 {
            let data = (0..<480).map { Float(packet * 480 + $0) }.withUnsafeBytes { Data($0) }
            while !ring.write(data), DispatchTime.now().uptimeNanoseconds < timeout {
                Thread.sleep(forTimeInterval: 0.0001)
            }
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
        XCTAssertFalse(result.failed)
    }

    func testStereoIntegrityAcrossRingWrapAndArbitraryRenderSizes() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { left.deallocate(); right.deallocate() }
        var produced = 0
        var consumed = 0
        for cycle in 0..<2000 {
            while ring.snapshot().queuedFrames < 4000 {
                let data = pcm(start: produced, frames: 480)
                XCTAssertTrue(ring.write(data)); produced += 480
            }
            let count = [256, 480, 1024][cycle % 3]
            XCTAssertEqual(ring.render(frameCount: count, left: left, right: right), count)
            for frame in 0..<count {
                XCTAssertEqual(left[frame], Float(consumed + frame))
                XCTAssertEqual(right[frame], -Float(consumed + frame))
            }
            consumed += count
        }
        XCTAssertEqual(ring.snapshot().underruns, 0)
        XCTAssertEqual(ring.snapshot().renderedFrames, UInt64(consumed))
    }

    func testFullRingRejectsNewDataWithoutOverwritingUnreadAudio() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480)
        for index in 0..<12 { XCTAssertTrue(ring.write(pcm(start: index * 480, frames: 480))) }
        XCTAssertFalse(ring.write(pcm(start: 99_999, frames: 480)))
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 5760)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 5760)
        defer { left.deallocate(); right.deallocate() }
        XCTAssertEqual(ring.render(frameCount: 5760, left: left, right: right), 5760)
        XCTAssertEqual(left[5759], 5759)
        XCTAssertEqual(right[5759], -5759)
        XCTAssertEqual(ring.snapshot().queuedFrames, 0)
    }

    func testMissingDataIsZeroFilledAndRebufferedWithoutReplayingOldSamples() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480)
        let output = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { output.deallocate() }
        XCTAssertEqual(ring.render(frameCount: 1024, left: output), 0)
        XCTAssertEqual(ring.snapshot().underruns, 0) // startup is not an underrun
        let data = [Float](repeating: 0.25, count: 480).withUnsafeBytes { Data($0) }
        for _ in 0..<5 { XCTAssertTrue(ring.write(data)) }
        XCTAssertEqual(ring.render(frameCount: 1024, left: output), 1024)
        XCTAssertEqual(ring.render(frameCount: 1024, left: output), 1024)
        XCTAssertEqual(ring.render(frameCount: 1024, left: output), 352)
        XCTAssertEqual(output[351], 0.25)
        XCTAssertEqual(output[352], 0)
        XCTAssertEqual(output[1023], 0)
        XCTAssertEqual(ring.snapshot().underruns, 1)
        XCTAssertEqual(ring.render(frameCount: 1024, left: output), 0)
        XCTAssertFalse(ring.write(Data([1, 2, 3])))
    }

    func testDelayedApplicationCallbacksAreNotRequiredToRenderEveryQuantum() throws {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires Swift atomics") }
        let ring = RelayPCMRenderRing(channelCount: 2, framesPerPacket: 480)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { left.deallocate(); right.deallocate() }
        for index in 0..<8 { XCTAssertTrue(ring.write(pcm(start: index * 480, frames: 480))) }
        // Hardware consumes 1024 frames per cycle. Producer adds at the PCM rate.
        // No player completion callback or polling is used to release capacity.
        var generated = 3840
        for cycle in 1...1000 {
            XCTAssertEqual(ring.render(frameCount: 1024, left: left, right: right), 1024)
            let due = 3840 + (cycle * 1024 / 480) * 480
            while generated < due {
                XCTAssertTrue(ring.write(pcm(start: generated, frames: 480)))
                generated += 480
            }
        }
        XCTAssertEqual(ring.snapshot().underruns, 0)
    }

    private func pcm(start: Int, frames: Int) -> Data {
        (0..<frames).flatMap { [Float(start + $0), -Float(start + $0)] }.withUnsafeBytes { Data($0) }
    }
}

private final class RenderTestResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var failed: Bool { lock.withLock { value } }
    func fail() { lock.withLock { value = true } }
}
