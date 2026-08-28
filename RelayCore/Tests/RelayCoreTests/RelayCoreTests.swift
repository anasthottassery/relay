import XCTest
@testable import RelayCore

final class RelayCoreTests: XCTestCase {

    func testAudioPacketStoresValues() {
        let payload = Data([1, 2, 3, 4])

        let packet = RelayPacket(
            type: .audio,
            sequence: 42,
            payload: payload
        )

        XCTAssertEqual(packet.type, .audio)
        XCTAssertEqual(packet.sequence, 42)
        XCTAssertEqual(packet.payload, payload)
    }
}