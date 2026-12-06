import XCTest
import Network
@testable import Relay

@MainActor final class RelayMenuBarActionTests: XCTestCase {
    func testPrimaryClickUsesConnectionAndSecondaryAlwaysShowsMenu() {
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: false, connected: false), .menu)
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: false, connected: true), .listening)
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: true, connected: false), .menu)
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: true, connected: true), .menu)
    }

    func testReceiverMetadataMustMatchItsAdvertisedIdentityAndVersion() throws {
        let id = UUID()
        let endpoint = NWEndpoint.service(name: "RelayReceiver-" + id.uuidString, type: "_relay-recv._tcp", domain: "local.", interface: nil)
        let valid = NWTXTRecord(["v": "1", "id": id.uuidString, "name": "Phone\nname"])
        let device = try XCTUnwrap(RelayReceiverBrowser.device(endpoint: endpoint, txt: valid))
        XCTAssertEqual(device.id, id)
        XCTAssertEqual(device.name, "Phonename")
        XCTAssertNil(RelayReceiverBrowser.device(endpoint: endpoint, txt: NWTXTRecord(["v": "2", "id": id.uuidString])))
        XCTAssertNil(RelayReceiverBrowser.device(endpoint: endpoint, txt: NWTXTRecord(["v": "1", "id": UUID().uuidString])))
        let model = RelayMacModel()
        model.connectReceiver(device) // A cached/removed row is not current availability.
        XCTAssertNil(model.connectingReceiver)
        XCTAssertFalse(model.connected)
    }

    func testPauseDoesNotPretendToSucceedWithoutAnActiveStream() {
        let model = RelayMacModel()
        model.connected = true
        model.sharing = true
        model.toggleListening()
        XCTAssertFalse(model.changingListening)
        XCTAssertFalse(model.listeningPaused)
        XCTAssertNotNil(model.errorMessage)
        // A listening action does not call Stop Sharing as a substitute for pause.
        XCTAssertTrue(model.sharing)
    }
}
