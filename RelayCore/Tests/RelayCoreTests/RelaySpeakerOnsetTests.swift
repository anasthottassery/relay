import XCTest
@testable import RelayCore

final class RelaySpeakerOnsetTests: XCTestCase {
    private struct Result {
        var firstMS: Double?
        var firstPrime = 0
        var renderTarget = 0
        var missing = 0
        var overflows = 0
        var underruns: UInt64 = 0
    }

    /// Time from arrival of the first complete packet to the first callback
    /// returning real samples. Includes network playout and renderer priming.
    /// The simulated render clock is independent of the 5 ms network timer.
    private func run(_ priority: RelayPlaybackPriority, quantum: Int, durationMS: Int = 1_000,
                     ratePPM: Double = 0, jitter: Bool = false) throws -> Result {
        guard #available(macOS 15, iOS 18, *) else { throw XCTSkip("Requires atomics") }
        let pcm = [Float](repeating: 0.25, count: 480).withUnsafeBytes { Data($0) }
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: pcm.count, reclaimDelay: true, priority: priority)
        let ring = RelayPCMRenderRing(channelCount: 1, framesPerPacket: 480, priority: priority)
        var samples = [Float](repeating: 0, count: quantum)
        var result = Result()
        var nextRender = 0.0
        var sequence: UInt32 = 0
        let step = Double(quantum) / 48 / (1 + ratePPM / 1_000_000)
        for ms in 0...durationMS {
            let now = UInt64(ms) * 1_000_000
            // Alternate 10 and 20 ms delivery batches, then perturb the
            // worker tick occasionally by one millisecond.
            if !jitter || (ms.isMultiple(of: 10) && ms % 30 != 10) {
                while Int(sequence) * 10 <= ms {
                    _ = playout.insert(RelayPacket(type: .audio, sequence: sequence, payload: pcm), now: now)
                    sequence &+= 1
                }
            }
            let offset = jitter && (ms / 5).isMultiple(of: 7) ? 1 : 0
            if ms % 5 == offset {
                while let out = playout.pop(now: now) {
                    if out.concealed { result.missing += 1 }
                    if !ring.write(out.packet.payload, catchingUp: out.packet.isCatchingUp) { result.overflows += 1 }
                }
            }
            if nextRender < Double(ms + 1) {
                let count = ring.render(frameCount: quantum, left: &samples)
                if count > 0, result.firstMS == nil {
                    XCTAssertEqual(count, quantum)
                    XCTAssertEqual(samples[0], 0.25, accuracy: 0.0001)
                    result.firstMS = nextRender
                }
                nextRender += step
            }
        }
        result.firstPrime = ring.firstPrimeFrames
        result.renderTarget = ring.snapshot().targetFrames
        result.underruns = ring.snapshot().underruns
        print("onset test \(priority.rawValue) quantum=\(quantum) ppm=\(ratePPM) \(result)")
        return result
    }

    func testFirstRealAudioOnObservedAndSmallerCallbacks() throws {
        let baseline = try run(.continuity, quantum: 1024)
        XCTAssertEqual(baseline.renderTarget, 2912)
        let oldStart = try XCTUnwrap(baseline.firstMS)
        for quantum in [256, 1024] {
            let video = try run(.video, quantum: quantum)
            XCTAssertLessThan(try XCTUnwrap(video.firstMS), oldStart - 50)
            XCTAssertLessThan(video.firstPrime, baseline.firstPrime)
            XCTAssertLessThan(video.renderTarget, baseline.renderTarget)
            XCTAssertEqual(video.missing, 0)
            XCTAssertEqual(video.underruns, 0)
            XCTAssertEqual(video.overflows, 0)
        }
    }

    func testVideoRendersThroughSmallBatchesAndOpposingClockDrift() throws {
        for quantum in [256, 1024] {
            for ppm in [-1000.0, 1000.0] {
                let video = try run(.video, quantum: quantum, durationMS: 25_000, ratePPM: ppm, jitter: true)
                XCTAssertNotNil(video.firstMS)
                XCTAssertEqual(video.missing, 0)
                XCTAssertEqual(video.underruns, 0)
                XCTAssertEqual(video.overflows, 0)
            }
        }
    }
}
