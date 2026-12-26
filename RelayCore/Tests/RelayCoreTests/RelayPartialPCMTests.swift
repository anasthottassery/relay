import Foundation
import XCTest
@testable import RelayCore

final class RelayPartialPCMTests: XCTestCase {
    private let streamID = UUID()

    private var stereo: RelayAudioFormat {
        RelayAudioFormat(sampleRateHz: 48_000, channelCount: 2, channelLayout: .stereoLeftRight, framesPerPacket: 480)
    }

    private func packet(_ sequence: UInt32, _ format: RelayAudioFormat) -> RelayPacket {
        let samples = (0..<(format.maximumPayloadBytes / 4)).map { i in
            Float(i.isMultiple(of: 2) ? 0.75 : -0.5)
        }
        return RelayPacket(type: .audio, sequence: sequence, payload: samples.withUnsafeBytes { Data($0) })
    }

    private func fragment(_ packet: RelayPacket, _ index: Int) throws -> RelayMediaDatagram {
        let bytes = RelayMediaDatagram.encode(packet: packet, streamID: streamID)
        return try XCTUnwrap(RelayMediaDatagram.decode(bytes[index]))
    }

    private func sample(_ payload: Data, _ frame: Int, _ channel: Int) -> Float {
        payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: frame * 8 + channel * 4, as: Float.self) }
    }

    func testSingleMissingFragmentAcrossAllV1FormatsKeepsEveryOtherByte() throws {
        for format in RelayAudioFormat.standardCapabilities {
            let original = packet(10, format)
            let pieces = RelayMediaDatagram.encode(packet: original, streamID: streamID)
            for missing in pieces.indices {
                var reassembler = RelayLiveMediaBuffering.makeReassembler(streamID: streamID, payloadBytes: original.payload.count)
                var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: original.payload.count)
                _ = playout.insert(packet(9, format), now: 0)
                _ = playout.insert(packet(11, format), now: 20_000_000)
                for index in pieces.indices.reversed() where index != missing {
                    let piece = try fragment(original, index)
                    XCTAssertNil(reassembler.accept(piece, now: 30_000_000))
                    XCTAssertNil(reassembler.accept(piece, now: 31_000_000))
                }
                let first = try XCTUnwrap(playout.pop(now: 80_000_000, reassembler: reassembler, format: format))
                XCTAssertFalse(first.concealed)
                XCTAssertNil(playout.pop(now: 89_999_999, reassembler: reassembler, format: format))
                // Use the next 5 ms worker tick. Drift correction moves the
                // second deadline a few nanoseconds beyond nominal 90 ms.
                let output = try XCTUnwrap(playout.pop(now: 95_000_000, reassembler: reassembler, format: format))
                XCTAssertEqual(output.packet.sequence, 10)
                XCTAssertTrue(output.concealed)
                let data = output.packet.payload
                XCTAssertEqual(data.count, original.payload.count)
                let range = missing * 960..<min(data.count, (missing + 1) * 960)
                XCTAssertEqual(data.prefix(range.lowerBound), original.payload.prefix(range.lowerBound))
                XCTAssertEqual(data.suffix(from: range.upperBound), original.payload.suffix(from: range.upperBound))
                XCTAssertEqual(output.retainedPartialFrames, (data.count - range.count) / format.bytesPerFrame)
                XCTAssertEqual(playout.targetPackets, 8)
                let following = try XCTUnwrap(playout.pop(now: 105_000_000, reassembler: reassembler, format: format))
                XCTAssertEqual(following.packet.sequence, 11)
                XCTAssertFalse(following.concealed)
            }
        }
    }

    func testAdjacentHolesTaperStereoWithoutMixingChannels() throws {
        let source = packet(10, stereo)
        let result = try XCTUnwrap(RelayPartialPCM(format: stereo,
            fragments: [0: try fragment(source, 0).payload, 3: try fragment(source, 3).payload],
            previous: nil, next: nil))
        XCTAssertEqual(result.retainedFrames, 240)
        for i in 0..<24 {
            let gain = Float(24 - i) / 25
            for frame in [120 + i, 359 - i] {
                XCTAssertEqual(sample(result.payload, frame, 0), 0.75 * gain, accuracy: 0.00001)
                XCTAssertEqual(sample(result.payload, frame, 1), -0.5 * gain, accuracy: 0.00001)
            }
        }
        XCTAssertTrue(result.payload[(144 * 8)..<(336 * 8)].allSatisfy { $0 == 0 })
    }

    func testLateCompletionAfterWrapCanTeachJitterButNeverReplays() throws {
        let source = packet(0, stereo)
        var assembler = RelayLiveMediaBuffering.makeReassembler(streamID: streamID, payloadBytes: 3840)
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 3840)
        _ = playout.insert(packet(.max, stereo), now: 0)
        for index in 1...3 { _ = assembler.accept(try fragment(source, index), now: 15_000_000) }
        _ = playout.pop(now: 80_000_000, reassembler: assembler, format: stereo)
        let output = try XCTUnwrap(playout.pop(now: 95_000_000, reassembler: assembler, format: stereo))
        XCTAssertEqual(output.retainedPartialFrames, 360)
        XCTAssertEqual(sample(output.packet.payload, 0, 0), 0.72, accuracy: 0.00001)
        let complete = try XCTUnwrap(assembler.accept(try fragment(source, 0), now: 95_000_000))
        XCTAssertEqual(playout.insert(complete, now: 95_000_000), .late)
        XCTAssertGreaterThan(playout.targetPackets, 8)
        _ = playout.insert(packet(1, stereo), now: 96_000_000)
        let next = try XCTUnwrap(playout.pop(now: 135_000_000, reassembler: assembler, format: stereo))
        XCTAssertEqual(next.packet.sequence, 1)
        XCTAssertFalse(next.concealed)
    }

    func testExpiredAndAbsentAudioStaySilent() throws {
        var assembler = RelayMediaReassembler(streamID: streamID, payloadBytes: 3840, lifetimeNanoseconds: 20_000_000)
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 3840)
        _ = playout.insert(packet(1, stereo), now: 0)
        _ = assembler.accept(try fragment(packet(2, stereo), 0), now: 70_000_000)
        _ = playout.pop(now: 80_000_000, reassembler: assembler, format: stereo)
        for time: UInt64 in [95_000_000, 105_000_000] {
            let output = try XCTUnwrap(playout.pop(now: time, reassembler: assembler, format: stereo))
            XCTAssertTrue(output.concealed)
            XCTAssertEqual(output.retainedPartialFrames, 0)
            XCTAssertEqual(output.packet.payload, Data(count: 3840))
        }
    }

    func testTenSecondsOfMixedLossAgainstWholePacketSilence() throws {
        let format = stereo
        let payload = packet(0, format).payload
        var reassembler = RelayLiveMediaBuffering.makeReassembler(streamID: streamID, payloadBytes: payload.count)
        var baseline = RelayLiveMediaBuffering.makePlayout(payloadBytes: payload.count)
        var live = baseline
        var emitted = 0, oldSilent = 0, newSilent = 0, retained = 0
        for ms in stride(from: 0, through: 10_100, by: 5) {
            let now = UInt64(ms) * 1_000_000
            reassembler.expire(now: now)
            if ms < 10_000, ms.isMultiple(of: 10) {
                let index = ms / 10
                let packet = RelayPacket(type: .audio, sequence: UInt32(index), payload: payload)
                let datagrams = RelayMediaDatagram.encode(packet: packet, streamID: streamID)
                for i in datagrams.indices.reversed() {
                    if index % 100 == 99 { continue } // Ten fully absent packets.
                    if index % 10 == 5 && i == (index / 10) % 4 { continue } // 100 single-fragment holes.
                    let piece = try XCTUnwrap(RelayMediaDatagram.decode(datagrams[i]))
                    if let completed = reassembler.accept(piece, now: now) {
                        XCTAssertEqual(baseline.insert(completed, now: now), .accepted)
                        XCTAssertEqual(live.insert(completed, now: now), .accepted)
                    }
                }
            }
            let old = baseline.pop(now: now)
            let new = live.pop(now: now, reassembler: reassembler, format: format)
            XCTAssertEqual(old?.packet.sequence, new?.packet.sequence, "Deadline changed at \(ms) ms")
            guard let old, let new else { continue }
            XCTAssertEqual(new.packet.sequence, UInt32(emitted))
            XCTAssertEqual(old.concealed, new.concealed)
            if old.packet.payload.allSatisfy({ $0 == 0 }) { oldSilent += 1 }
            if new.packet.payload.allSatisfy({ $0 == 0 }) { newSilent += 1 }
            retained += new.retainedPartialFrames
            emitted += 1
            if emitted == 1_000 { break }
        }
        XCTAssertEqual(emitted, 1_000)
        XCTAssertEqual(oldSilent, 110)
        XCTAssertEqual(newSilent, 10)
        XCTAssertEqual(retained, 36_000)
        XCTAssertEqual(live.targetPackets, 8)
    }

    func testDiagnosticsCountRetainedFramesInsideMisses() {
        var summary = RelayPlayoutDiagnostics()
        summary.arrival(now: 0, targetPackets: 8)
        summary.output(now: 90_000_000, sequence: 0, concealed: true, targetPackets: 8, retainedPartialFrames: 360)
        summary.output(now: 1_010_000_000, sequence: 1, concealed: true, targetPackets: 8, retainedPartialFrames: 120)
        summary.output(now: 1_020_000_000, sequence: 2, concealed: true, targetPackets: 8)
        let report = summary.context
        XCTAssertEqual(report["streamConcealedPackets"], "3")
        XCTAssertEqual(report["partialPlayoutPackets"], "2")
        XCTAssertEqual(report["partialPlayoutRetainedFrames"], "480")
        XCTAssertEqual(report["postWarmupPartialPlayoutPackets"], "1")
    }
}
