import XCTest
import AppKit
@testable import Relay

@MainActor final class RelayWindowLifecycleTests: XCTestCase {
    func testNativeMenuContainsSetupActions() async throws {
        for _ in 0..<100 {
            if NSApp.windows.contains(where: { $0.identifier?.rawValue == "relay.main" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        func titles(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { [$0.title] + ($0.submenu.map(titles) ?? []) }
        }
        let menu = try XCTUnwrap(NSApp.mainMenu)
        let items = titles(menu)
        let headings = menu.items.map(\.title)
        XCTAssertTrue(headings.contains("Pair iPhone"))
        XCTAssertTrue(headings.contains("Settings"))
        XCTAssertTrue(items.contains("Show Pairing Code…"))
        XCTAssertTrue(items.contains("Open Relay Settings…"))
        XCTAssertTrue(items.contains("Settings…"))
        #if DEBUG
        XCTAssertTrue(headings.contains("Diagnostics"))
        XCTAssertTrue(items.contains("Open Diagnostics…"))
        #endif
    }

    func testLaunchCloseAndReopenKeepTheSameSessionAndStatusItem() async throws {
        for _ in 0..<100 {
            if NSApp.windows.contains(where: { $0.identifier?.rawValue == "relay.main" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "relay.main" })
        let owner = try XCTUnwrap(window.delegate as? RelayAppDelegate)
        let transport = owner.model.transport
        let item = try XCTUnwrap(owner.statusItem)
        let logo = try XCTUnwrap(item.button?.image)
        XCTAssertTrue(logo.isTemplate)
        XCTAssertEqual(logo.size.width, 24)
        XCTAssertGreaterThan(logo.size.width / logo.size.height, 1.6)
        XCTAssertLessThan(logo.size.width / logo.size.height, 1.8)
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenNone))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenDisallowsTiling))
        XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isEnabled, false)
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
