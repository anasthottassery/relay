import Foundation
import XCTest
@testable import RelayCore

final class RelayMediaGrantTests: XCTestCase {
    private let stream = UUID()

    func testOptionalNegotiationKeepsV1Default() throws {
        let old = RelayControlMessage(kind: .hello)
        let bytes = try RelayControlCodec.encode(old)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("supportsMediaGrants"))
        XCTAssertNil(try RelayControlCodec.decode(bytes).supportsMediaGrants)
        let hello = RelayControlMessage(kind: .hello, supportsMediaGrants: true)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(hello)), hello)
        let offer = RelayMediaOffer(port: 1234, key: Data(repeating: 1, count: 32), usesMediaGrants: true)
        let message = RelayControlMessage(kind: .audioFormatOffer, mediaOffer: offer)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(message)), message)
    }

    func testGrantIsStrictAndBoundToStream() {
        for probe in [false, true] {
            let grant = RelayMediaGrant(id: 0x0102030405060708, probe: probe)
            let bytes = grant.encode(streamID: stream)
            XCTAssertEqual(Array(bytes.suffix(8)), Array(1...8))
            XCTAssertEqual(RelayMediaGrant.decode(bytes, streamID: stream), grant)
            XCTAssertNil(RelayMediaGrant.decode(bytes, streamID: UUID()))
            XCTAssertNil(RelayMediaGrant.decode(bytes.dropLast(), streamID: stream))
            for index in [0, 4, 5, 6, 7] {
                var bad = bytes
                bad[index] = 9
                XCTAssertNil(RelayMediaGrant.decode(bad, streamID: stream))
            }
            XCTAssertNil(RelayMediaGrant.decode(bytes.prefix(24) + Data(count: 8), streamID: stream))
        }
    }

    func testReassemblyRejectsMixedIDsAndRetainsPartialProvenance() throws {
        let format = RelayAudioFormat(sampleRateHz: 48_000, channelCount: 2,
                                      channelLayout: .stereoLeftRight, framesPerPacket: 480)
        let packet = RelayPacket(type: .audio, sequence: 4, payload: Data(repeating: 1, count: 3840), capturedAt: 77)
        let old = RelayMediaDatagram.encode(packet: packet, streamID: stream)
        XCTAssertEqual(old[0].count, 992)
        XCTAssertNil(RelayMediaDatagram.decode(old[0])?.grantID)
        let frames = RelayMediaDatagram.encode(packet: packet, streamID: stream, grantID: 23)
        XCTAssertEqual(frames[0].count, 1000)
        XCTAssertNil(RelayMediaDatagram.decode(frames[0].prefix(39)))
        var zero = frames[0]
        zero[32..<40] = Data(count: 8)
        XCTAssertNil(RelayMediaDatagram.decode(zero))
        var assembler = RelayLiveMediaBuffering.makeReassembler(streamID: stream, payloadBytes: 3840)
        let wrong = RelayMediaDatagram.encode(packet: packet, streamID: stream, grantID: 22)
        for bytes in [frames[3], old[1], wrong[1], frames[2], frames[0]] {
            XCTAssertNil(assembler.accept(try XCTUnwrap(RelayMediaDatagram.decode(bytes)), now: 0))
        }
        var playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: 3840)
        _ = playout.insert(RelayPacket(type: .audio, sequence: 3, payload: packet.payload), now: 0)
        _ = playout.pop(now: 80_000_000, reassembler: assembler, format: format)
        let partial = try XCTUnwrap(playout.pop(now: 95_000_000, reassembler: assembler, format: format))
        XCTAssertEqual(partial.retainedPartialFrames, 360)
        XCTAssertEqual(partial.packet.mediaGrantID, 23)
        let last = try XCTUnwrap(RelayMediaDatagram.decode(frames[1]))
        let full = try XCTUnwrap(assembler.accept(last, now: 100_000_000))
        XCTAssertEqual(full.mediaGrantID, 23)
        XCTAssertEqual(full.payload, packet.payload)
        XCTAssertNil(full.capturedAt)
    }

    func testFrameizerCarriesOldestCallbackAcrossBoundaries() {
        let f = RelayPCMFrameizer(framesPerPacket: 4, channelCount: 1)
        var sequence = UInt32.max
        func feed(_ count: Int, _ time: UInt64) -> [RelayPacket] {
            [Float](repeating: 1, count: count).withUnsafeBufferPointer {
                f.processCaptured($0, at: time, sequence: &sequence)
            }
        }
        XCTAssertTrue(feed(1, 50).isEmpty)
        XCTAssertTrue(feed(1, 60).isEmpty)
        let batch = feed(7, 70)
        XCTAssertEqual(batch.map(\.capturedAt), [50, 70])
        XCTAssertEqual(batch.map(\.sequence), [.max, 0])
        XCTAssertEqual(feed(3, 80).first?.capturedAt, 70)
        XCTAssertTrue(feed(2, 90).isEmpty)
        f.reset()
        XCTAssertEqual(feed(4, 100).first?.capturedAt, 100)
    }
}
