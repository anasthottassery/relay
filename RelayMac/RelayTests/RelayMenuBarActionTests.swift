import XCTest
@testable import Relay

@MainActor final class RelayMenuBarActionTests: XCTestCase {
    func testPrimaryClickUsesConnectionAndSecondaryAlwaysShowsMenu() {
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: false, connected: false), .menu)
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: false, connected: true), .listening)
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: true, connected: false), .menu)
        XCTAssertEqual(RelayMenuBarAction.resolve(secondary: true, connected: true), .menu)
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
