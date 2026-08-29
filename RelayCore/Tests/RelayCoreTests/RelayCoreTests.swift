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
}
