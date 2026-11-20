import XCTest
import AVFoundation
import RelayCore
@testable import Relay

@MainActor final class RelayCaptureDeliveryTests: XCTestCase {
    func testConversionAndDeliveryProgressWhileMainThreadIsBlocked() throws {
        let probe = CaptureDeliveryProbe()
        let source = RelaySystemAudioSource(onPackets: { probe.accept($0) }, onFailure: { XCTFail($0) })
        defer { source.stop() }
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000, channels: 2, interleaved: false))
        try source.prepareProcessing(format: format)
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1920))
        input.frameLength = 1920
        let channels = try XCTUnwrap(input.floatChannelData)
        channels[0].update(repeating: 0.25, count: 1920)
        channels[1].update(repeating: -0.5, count: 1920)
        for _ in 0..<4 {
            source.copyInput(input.audioBufferList)
            // Intentionally block MainActor. The previous UI handoff could not
            // satisfy this wait; the actual conversion timer must deliver itself.
            XCTAssertEqual(probe.arrived.wait(timeout: .now() + 1), .success)
        }
        source.stop()
        XCTAssertFalse(probe.usedMainThread)
        XCTAssertEqual(probe.packets.map(\.sequence), Array(0..<16))
        let expected = (0..<480).flatMap { _ in [Float(0.25), Float(-0.5)] }.withUnsafeBytes { Data($0) }
        XCTAssertTrue(probe.packets.allSatisfy { $0.payload == expected })
        source.copyInput(input.audioBufferList)
        XCTAssertEqual(probe.arrived.wait(timeout: .now() + 0.1), .timedOut)
        XCTAssertEqual(probe.packets.count, 16)
    }

    func testStoppedSourceCannotRestartItsConversionWorker() throws {
        let source = RelaySystemAudioSource(onPackets: { _ in XCTFail("Stopped source delivered audio") }, onFailure: { XCTFail($0) })
        source.stop()
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false))
        XCTAssertThrowsError(try source.prepareProcessing(format: format))
    }
}

private final class CaptureDeliveryProbe: @unchecked Sendable {
    let arrived = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var storage: [RelayPacket] = []
    private var onMain = false
    var packets: [RelayPacket] { lock.withLock { storage } }
    var usedMainThread: Bool { lock.withLock { onMain } }
    func accept(_ packets: [RelayPacket]) {
        lock.withLock { storage += packets; onMain = onMain || Thread.isMainThread }
        arrived.signal()
    }
}
