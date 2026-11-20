import XCTest
@testable import RelayCore

final class RelayPeerBookmarkTests: XCTestCase {
    func testBookmarkRoundTripStoresServiceLocatorOnly() throws {
        let peer = RelayPeerBookmark(name: "Anas’s Mac", domain: "local.")
        let encoded = try JSONEncoder().encode(peer)
        XCTAssertEqual(try JSONDecoder().decode(RelayPeerBookmark.self, from: encoded), peer)
        XCTAssertTrue(peer.isValid)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["name", "domain"])
    }
    func testMalformedStoredLocatorsAreNotReconnectTargets() {
        XCTAssertFalse(RelayPeerBookmark(name: "", domain: "local.").isValid)
        XCTAssertFalse(RelayPeerBookmark(name: "Mac\nInjected", domain: "local.").isValid)
        XCTAssertFalse(RelayPeerBookmark(name: String(repeating: "📱", count: 16), domain: "local.").isValid)
        XCTAssertFalse(RelayPeerBookmark(name: "Mac", domain: "").isValid)
    }
    func testAdvertisedNamesRespectBonjourUTF8ByteLimit() {
        let name = RelayPeerBookmark.serviceName(from: String(repeating: "📱", count: 40))
        XCTAssertLessThanOrEqual(name.utf8.count, 63)
        XCTAssertTrue(RelayPeerBookmark(name: name, domain: "local.").isValid)
        XCTAssertEqual(RelayPeerBookmark.serviceName(from: "\n\t"), "RelayMac")
    }
}
