import XCTest
import AppKit
@testable import Relay

@MainActor final class RelayWindowLifecycleTests: XCTestCase {
    func testLaunchCloseAndReopenKeepTheSameSessionAndStatusItem() async throws {
        for _ in 0..<100 {
            if NSApp.windows.contains(where: { $0.identifier?.rawValue == "relay.main" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "relay.main" })
        let owner = try XCTUnwrap(window.delegate as? RelayAppDelegate)
        let transport = owner.model.transport
        let item = try XCTUnwrap(owner.statusItem)
        XCTAssertNotNil(item.button?.image)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        window.performClose(nil)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(owner.statusItem === item)
        XCTAssertTrue(owner.model.transport === transport)
        owner.showWindow()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
    }
}
