import XCTest
@testable import RelayCore

final class RelayCompactPCMTests: XCTestCase {
    let stream = UUID()
    let format = RelayAudioFormat.standardCapabilities.first { RelayCompactPCM.supports($0) }!

    private func packet(_ sequence: UInt32, sample: Float = 0.5) -> RelayPacket {
        let samples = (0..<960).map { $0.isMultiple(of: 2) ? sample : -sample }
        return RelayPacket(type: .audio, sequence: sequence, payload: samples.withUnsafeBytes { Data($0) })
    }

    func testChannelCopyReproducesAllStereoSamplesExactlyOrFallsBack() throws {
        for silent in [false, true] {
            let samples = (0..<960).map { silent ? Float.zero : Float(($0 / 2) * 127 - 32768) / 32768 }
            let audio = RelayPacket(type: .audio, sequence: .max, payload: samples.withUnsafeBytes { Data($0) })
            let packed = RelayMediaDatagram.encode(packet: audio, streamID: stream, grantID: 7,
                                                   compact16: true, channelCopy: true)
            XCTAssertEqual(packed.map(\.count), [silent ? 42 : 1000])
            let bytes = try XCTUnwrap(packed.first)
            XCTAssertNil(RelayMediaDatagram.decode(bytes, compact16: true))
            XCTAssertNil(RelayMediaDatagram.decode(bytes, compact16: false, channelCopy: true))
            let fragment = try XCTUnwrap(RelayMediaDatagram.decode(bytes, compact16: true, channelCopy: true))
            var assembly = RelayLiveMediaBuffering.makeReassembler(streamID: stream, payloadBytes: 3840)
            let restored = try XCTUnwrap(assembly.accept(fragment, now: 1))
            XCTAssertEqual(restored.mediaGrantID, 7)
            XCTAssertEqual(restored.sequence, .max)
            XCTAssertEqual(restored.payload, audio.payload)
            for offset in [4, 5, 6, 7, 28, 29, 39] {
                var bad = bytes
                bad[offset] = offset == 39 ? 0 : 255
                XCTAssertNil(RelayMediaDatagram.decode(bad, compact16: true, channelCopy: true))
            }
            if silent {
                var bad = bytes
                bad[41] = 1
                XCTAssertNil(RelayMediaDatagram.decode(bad, compact16: true, channelCopy: true))
            }
        }
        var oneBit = Data(count: 3840)
        oneBit.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            bytes.storeBytes(of: Float(1.0 / 32768), toByteOffset: 3836, as: Float.self)
        }
        let stereo = RelayPacket(type: .audio, sequence: 13, payload: oneBit)
        let original = RelayMediaDatagram.encode(packet: stereo, streamID: stream, grantID: 1, compact16: true)
        let encoded = RelayMediaDatagram.encode(packet: stereo, streamID: stream, grantID: 1,
                                                compact16: true, channelCopy: true)
        XCTAssertEqual(encoded, original)
        XCTAssertEqual(encoded.count, 2)
    }

    func testStereoCoverageAndWireLoad() throws {
        let pcm = packet(.max)
        let v2 = RelayMediaDatagram.encode(packet: pcm, streamID: stream, grantID: 9)
        let v3 = RelayMediaDatagram.encode(packet: pcm, streamID: stream, grantID: 9, compact16: true)
        XCTAssertEqual(v2.map(\.count), [1000, 1000, 1000, 1000])
        XCTAssertEqual(v3.map(\.count), [1000, 1000])
        XCTAssertEqual(Array(v3[0].dropFirst(40).prefix(4)), [0, 64, 0, 192])
        var reassembler = RelayLiveMediaBuffering.makeReassembler(streamID: stream, payloadBytes: 3840)
        let last = try XCTUnwrap(RelayMediaDatagram.decode(v3[1], compact16: true))
        XCTAssertNil(reassembler.accept(last, now: 1))
        XCTAssertNil(reassembler.accept(last, now: 2))
        XCTAssertNil(reassembler.accept(try XCTUnwrap(RelayMediaDatagram.decode(v2[0])), now: 3))
        let first = try XCTUnwrap(RelayMediaDatagram.decode(v3[0], compact16: true))
        let output = try XCTUnwrap(reassembler.accept(first, now: 4))
        XCTAssertEqual(output.payload, pcm.payload)
        XCTAssertEqual(output.sequence, .max)
        XCTAssertEqual(output.mediaGrantID, 9)
        XCTAssertEqual(output.assembledAt, 4)
    }

    func testQuantizationLimitsAndSliceOffsets() {
        let values: [Float] = [-2, -1, -0.123, 0, 0.2, 1, 2, .nan, .infinity]
        var bytes = Data([0])
        values.withUnsafeBytes { bytes.append(contentsOf: $0) }
        let restored = RelayCompactPCM.expand(RelayCompactPCM.pack(bytes.dropFirst()))
        restored.withUnsafeBytes { raw in
            let valuesOut = Array(raw.bindMemory(to: Float.self))
            XCTAssertEqual(valuesOut[0], -1)
            for i in 1...5 { XCTAssertEqual(valuesOut[i], values[i], accuracy: 1.0 / 32768) }
            XCTAssertEqual(valuesOut[6], 32767.0 / 32768)
            XCTAssertEqual(Array(valuesOut.suffix(2)), [0, 0])
        }
    }

    func testMissingHalfIsPlayableAtOriginalDeadlineAndStillRepairable() throws {
        for index in 0...1 {
            let frames = RelayMediaDatagram.encode(packet: packet(2), streamID: stream, grantID: 2, compact16: true)
            var reassembler = RelayLiveMediaBuffering.makeReassembler(streamID: stream, payloadBytes: 3840)
            var clock = RelayLiveMediaBuffering.makePlayout(payloadBytes: 3840, reclaimDelay: true, priority: .video)
            _ = clock.insert(packet(1), now: 0)
            XCTAssertNil(reassembler.accept(try XCTUnwrap(RelayMediaDatagram.decode(frames[index], compact16: true)), now: 10))
            XCTAssertNil(clock.pop(now: 29_999_999, reassembler: reassembler, format: format))
            XCTAssertNotNil(clock.pop(now: 30_000_000, reassembler: reassembler, format: format))
            // Drift correction can put the deadline just after 40 ms.
            let partial = try XCTUnwrap(clock.pop(now: 45_000_000, reassembler: reassembler, format: format))
            XCTAssertEqual(partial.retainedPartialFrames, 240)
            XCTAssertEqual(partial.packet.mediaGrantID, 2)
            let range = (index * 1920)..<((index + 1) * 1920)
            XCTAssertEqual(partial.packet.payload[range], packet(2).payload[range])
            let rest = try XCTUnwrap(RelayMediaDatagram.decode(frames[1 - index], compact16: true))
            let full = try XCTUnwrap(reassembler.accept(rest, now: 46_000_000))
            XCTAssertEqual(full.payload, packet(2).payload)
            XCTAssertEqual(clock.insert(full, now: 46_000_000), .late)
        }
    }

    func testBothPeersMustAgreeAndOldOffersStayFullPrecision() throws {
        let legacy = RelayControlMessage(kind: .hello, supportsMediaGrants: true)
        let original = try RelayControlCodec.encode(legacy)
        XCTAssertFalse(String(decoding: original, as: UTF8.self).contains("supportsCompactPCM"))
        XCTAssertNil(try RelayControlCodec.decode(original).supportsCompactPCM)
        let hello = RelayControlMessage(kind: .hello, supportsMediaGrants: true, supportsCompactPCM: true)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(hello)), hello)
        let key = Data(repeating: 1, count: 32)
        let old = RelayMediaOffer(port: 1, key: key, usesMediaGrants: true)
        XCTAssertTrue(old.isCompatible(with: format, advertisedCompactPCM: true))
        XCTAssertNil(old.usesCompactPCM)
        let invalid = RelayMediaOffer(port: 1, key: key, usesCompactPCM: true)
        XCTAssertFalse(invalid.isValid)
        let offer = RelayMediaOffer(port: 1, key: key, usesMediaGrants: true, usesCompactPCM: true)
        let message = RelayControlMessage(kind: .audioFormatOffer, audioFormat: format, mediaOffer: offer)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(message)), message)
        XCTAssertFalse(offer.isCompatible(with: format, advertisedCompactPCM: false))
        for f in RelayAudioFormat.standardCapabilities {
            XCTAssertEqual(offer.isCompatible(with: f, advertisedCompactPCM: true), f == format)
        }
    }

    func testChannelCopyRequiresBothNegotiationAndCompactPCM() throws {
        let key = Data(repeating: 1, count: 32)
        XCTAssertFalse(RelayMediaOffer(port: 1, key: key, usesChannelCopy: true).isValid)
        let offer = RelayMediaOffer(port: 1, key: key, usesMediaGrants: true, usesCompactPCM: true, usesChannelCopy: true)
        XCTAssertFalse(offer.isCompatible(with: format, advertisedCompactPCM: true))
        XCTAssertTrue(offer.isCompatible(with: format, advertisedCompactPCM: true, advertisedChannelCopy: true))
        let hello = RelayControlMessage(kind: .hello, supportsMediaGrants: true, supportsCompactPCM: true,
                                        supportsChannelCopy: true)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(hello)), hello)
        let msg = RelayControlMessage(kind: .audioFormatOffer, mediaOffer: offer)
        XCTAssertEqual(try RelayControlCodec.decode(RelayControlCodec.encode(msg)), msg)
    }

    func testNegotiationAndWireValidation() throws {
        let frames = RelayMediaDatagram.encode(packet: packet(1), streamID: stream, grantID: 3, compact16: true)
        XCTAssertNil(RelayMediaDatagram.decode(frames[0]))
        XCTAssertNil(RelayMediaDatagram.decode(RelayMediaDatagram.encode(packet: packet(1), streamID: stream, grantID: 3)[0], compact16: true))
        XCTAssertTrue(RelayMediaDatagram.encode(packet: packet(1), streamID: stream, grantID: nil, compact16: true).isEmpty)
        for offset in [4, 6, 7, 28, 29, 39] {
            var invalid = frames[0]
            invalid[offset] = offset == 39 ? 0 : 255
            XCTAssertNil(RelayMediaDatagram.decode(invalid, compact16: true))
        }
        XCTAssertNil(RelayMediaDatagram.decode(frames[0].dropLast(), compact16: true))
        XCTAssertEqual(RelayAudioFormat.standardCapabilities.filter(RelayCompactPCM.supports), [format])
    }
}
