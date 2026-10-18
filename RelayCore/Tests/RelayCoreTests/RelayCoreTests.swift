import XCTest
@testable import RelayCore

final class RelayCoreTests: XCTestCase {

    func testAudioPacketRoundTrip() {
        let payload = Data([1, 2, 3, 4])

        let original = RelayPacket(
            type: .audio,
            sequence: 42,
            payload: payload
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.type, original.type)
        XCTAssertEqual(decoded?.sequence, original.sequence)
        XCTAssertEqual(decoded?.payload, original.payload)
    }

    func testControlPacketRoundTrip() {
        let payload = Data([10, 20, 30])

        let original = RelayPacket(
            type: .control,
            sequence: 100,
            payload: payload
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.type, original.type)
        XCTAssertEqual(decoded?.sequence, original.sequence)
        XCTAssertEqual(decoded?.payload, original.payload)
    }

    func testEmptyPayloadRoundTrip() {
        let original = RelayPacket(
            type: .audio,
            sequence: 0,
            payload: Data()
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.payload, Data())
    }

    func testLargeSequenceNumberRoundTrip() {
        let original = RelayPacket(
            type: .audio,
            sequence: UInt32.max,
            payload: Data([1])
        )

        let encoded = RelayPacketCodec.encode(original)
        let decoded = RelayPacketCodec.decode(encoded)

        XCTAssertEqual(decoded?.sequence, UInt32.max)
    }

    func testInvalidVersionIsRejected() {
        let data = Data([
            2,      // invalid version
            2,      // audio
            0, 0, 0, 0,
            0, 0, 0, 0
        ])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testInvalidPacketTypeIsRejected() {
        let data = Data([
            1,      // version
            99,     // invalid type
            0, 0, 0, 0,
            0, 0, 0, 0
        ])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testTruncatedHeaderIsRejected() {
        let data = Data([1, 2, 0, 0])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testTruncatedPayloadIsRejected() {
        let data = Data([
            1,      // version
            2,      // audio
            0, 0, 0, 1,  // sequence = 1
            0, 0, 0, 4,  // payload length = 4
            1, 2         // only 2 payload bytes
        ])

        XCTAssertNil(RelayPacketCodec.decode(data))
    }

    func testStreamDecoderReturnsCompleteFrame() {
        let decoder = RelayStreamDecoder()

        let payload = Data([1, 2, 3, 4])
        let framed = RelayFramer.frame(payload)

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first, payload)
    }

    func testStreamDecoderHandlesPartialFrame() {
        let decoder = RelayStreamDecoder()

        let payload = Data([1, 2, 3, 4])
        let framed = RelayFramer.frame(payload)

        let firstHalf = framed.prefix(3)
        let secondHalf = framed.dropFirst(3)

        XCTAssertTrue(
            decoder.append(Data(firstHalf)).isEmpty
        )

        let frames = decoder.append(Data(secondHalf))

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first, payload)
    }

    func testStreamDecoderHandlesMultipleFrames() {
        let decoder = RelayStreamDecoder()

        let first = Data([1, 2])
        let second = Data([3, 4, 5])

        var combined = RelayFramer.frame(first)
        combined.append(RelayFramer.frame(second))

        let frames = decoder.append(combined)

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], first)
        XCTAssertEqual(frames[1], second)
    }

    func testStreamDecoderKeepsIncompleteSecondFrame() {
        let decoder = RelayStreamDecoder()

        let first = Data([1, 2])
        let second = Data([3, 4, 5, 6])

        var combined = RelayFramer.frame(first)

        let secondFramed = RelayFramer.frame(second)

        combined.append(secondFramed.prefix(5))

        let firstResult = decoder.append(combined)

        XCTAssertEqual(firstResult.count, 1)
        XCTAssertEqual(firstResult[0], first)

        let remaining = secondFramed.dropFirst(5)

        let secondResult = decoder.append(
            Data(remaining)
        )

        XCTAssertEqual(secondResult.count, 1)
        XCTAssertEqual(secondResult[0], second)
    }

    func testEmptyFrame() {
        let payload = Data()

        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testSingleCompleteFrame() {
        let payload = Data("hello".utf8)

        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testPartialHeader() {
        let payload = Data("hello".utf8)
        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let firstPart = Data(framed.prefix(2))
        let secondPart = Data(framed.dropFirst(2))

        XCTAssertTrue(decoder.append(firstPart).isEmpty)

        let frames = decoder.append(secondPart)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testPartialPayload() {
        let payload = Data("hello world".utf8)
        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let splitIndex = 4 + 5

        let firstPart = Data(framed.prefix(splitIndex))
        let secondPart = Data(framed.dropFirst(splitIndex))

        XCTAssertTrue(decoder.append(firstPart).isEmpty)

        let frames = decoder.append(secondPart)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testMultipleFramesInOneAppend() {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)

        var combined = RelayFramer.frame(firstPayload)
        combined.append(RelayFramer.frame(secondPayload))

        let decoder = RelayStreamDecoder()

        let frames = decoder.append(combined)

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0], firstPayload)
        XCTAssertEqual(frames[1], secondPayload)
    }

    func testMultipleFramesAcrossAppends() {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)

        let firstFrame = RelayFramer.frame(firstPayload)
        let secondFrame = RelayFramer.frame(secondPayload)

        let decoder = RelayStreamDecoder()

        XCTAssertEqual(decoder.append(firstFrame).count, 1)

        let frames = decoder.append(secondFrame)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], secondPayload)
    }

    func testIncompleteSecondFrameIsKept() {
        let firstPayload = Data("first".utf8)
        let secondPayload = Data("second".utf8)

        let firstFrame = RelayFramer.frame(firstPayload)
        let secondFrame = RelayFramer.frame(secondPayload)

        var combined = firstFrame
        combined.append(secondFrame.prefix(5))

        let decoder = RelayStreamDecoder()

        let firstResult = decoder.append(combined)

        XCTAssertEqual(firstResult.count, 1)
        XCTAssertEqual(firstResult[0], firstPayload)

        let remaining = Data(secondFrame.dropFirst(5))
        let secondResult = decoder.append(remaining)

        XCTAssertEqual(secondResult.count, 1)
        XCTAssertEqual(secondResult[0], secondPayload)
    }

    func testMaximumFrameSizeIsAccepted() {
        let payload = Data(
            repeating: 0x01,
            count: RelayFramer.maximumFrameSize
        )

        let framed = RelayFramer.frame(payload)
        let decoder = RelayStreamDecoder()

        let frames = decoder.append(framed)

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0], payload)
    }

    func testOversizedFrameIsRejected() {
        let oversizedLength = UInt32(RelayFramer.maximumFrameSize + 1)

        var data = Data()

        data.append(UInt8((oversizedLength >> 24) & 0xFF))
        data.append(UInt8((oversizedLength >> 16) & 0xFF))
        data.append(UInt8((oversizedLength >> 8) & 0xFF))
        data.append(UInt8(oversizedLength & 0xFF))

        let decoder = RelayStreamDecoder()

        XCTAssertTrue(decoder.append(data).isEmpty)
    }

    func testControlMessageRoundTrip() throws {
        let requestID = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!
        let original = RelayControlMessage(
            kind: .hello,
            protocolVersion: RelayControlMessage.currentProtocolVersion,
            requestID: requestID,
            deviceName: "RelayIOS"
        )

        let encoded = try RelayControlCodec.encode(original)
        let decoded = try RelayControlCodec.decode(encoded)

        XCTAssertEqual(decoded, original)
    }

    func testHelloRelayRequestAndAcknowledgementRoundTripThroughStream() throws {
        let decoder = RelayStreamDecoder()
        let requestID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

        let hello = RelayControlMessage(
            kind: .hello,
            requestID: requestID,
            deviceName: "RelayIOS"
        )
        let helloPayload = try RelayControlCodec.encode(hello)
        let helloPacket = RelayPacket(
            type: .control,
            sequence: 0,
            payload: helloPayload
        )
        let wireBytes = RelayFramer.frame(RelayPacketCodec.encode(helloPacket))

        // Simulate TCP splitting a single framed packet across separate reads.
        let split = min(7, wireBytes.count)
        XCTAssertTrue(decoder.append(Data(wireBytes.prefix(split))).isEmpty)
        let completedFrames = decoder.append(Data(wireBytes.dropFirst(split)))
        XCTAssertEqual(completedFrames.count, 1)

        let receivedPacket = try XCTUnwrap(RelayPacketCodec.decode(completedFrames[0]))
        XCTAssertEqual(receivedPacket.type, .control)
        let receivedHello = try RelayControlCodec.decode(receivedPacket.payload)
        XCTAssertEqual(receivedHello, hello)

        // Model the Mac response and verify the request ID is preserved for correlation.
        let acknowledgement = RelayControlMessage(
            kind: .helloAck,
            requestID: receivedHello.requestID,
            deviceName: "RelayMac"
        )
        let ackPayload = try RelayControlCodec.encode(acknowledgement)
        let ackPacket = RelayPacket(type: .control, sequence: 0, payload: ackPayload)
        let ackWireBytes = RelayFramer.frame(RelayPacketCodec.encode(ackPacket))
        let ackFrame = try XCTUnwrap(decoder.append(ackWireBytes).first)
        let receivedAckPacket = try XCTUnwrap(RelayPacketCodec.decode(ackFrame))
        let receivedAck = try RelayControlCodec.decode(receivedAckPacket.payload)

        XCTAssertEqual(receivedAck.kind, .helloAck)
        XCTAssertEqual(receivedAck.requestID, requestID)
        XCTAssertEqual(receivedAck.deviceName, "RelayMac")
    }

    func testInvalidControlPayloadIsRejected() {
        XCTAssertThrowsError(try RelayControlCodec.decode(Data("not-json".utf8)))
    }

}
