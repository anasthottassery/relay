import XCTest
import RelayCore
@testable import Relay

@MainActor final class RelayDashboardStoreTests: XCTestCase {
    func testStatusDoesNotFlickerThroughTransportMessages() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayDashboardTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        transport.onConnectionPhase?(.connecting)
        let connectingDetail = store.statusDetail
        transport.onConnectionStatus?("TCP ready")
        transport.onConnectionPhase?(.validating)
        transport.onConnectionStatus?("Checking protocol compatibility")
        XCTAssertEqual(store.statusDetail, connectingDetail)
        XCTAssertFalse(store.connected)
        transport.onConnectionPhase?(.connected)
        let readyDetail = store.statusDetail
        transport.onConnectionStatus?("Connected to RelayMac")
        XCTAssertEqual(store.statusDetail, readyDetail)
        XCTAssertTrue(store.connected)
        transport.onConnectionPhase?(.disconnected)
        let disconnectedDetail = store.statusDetail
        transport.onListeningState?(RelayListeningState(), nil)
        transport.onConnectionStatus?("Disconnected")
        XCTAssertEqual(store.statusDetail, disconnectedDetail)
        XCTAssertFalse(store.connected)
    }
    func testConnectionDoesNotStartSharingAndLossClearsSharing() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayDashboardTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        var listening = RelayListeningState()
        listening.start()
        transport.onListeningState?(listening, nil)
        XCTAssertEqual(store.sharing, .idle)
        transport.onConnectionPhase?(.validating)
        XCTAssertFalse(store.connected)
        transport.onConnectionPhase?(.connected)
        XCTAssertEqual(store.sharing, .idle)
        transport.onListeningState?(listening, nil)
        XCTAssertEqual(store.sharing, .sharing)
        listening.interruptionBegan()
        transport.onListeningState?(listening, nil)
        XCTAssertEqual(store.sharing, .paused)
        transport.onConnectionPhase?(.disconnected)
        XCTAssertFalse(store.connected)
        XCTAssertEqual(store.sharing, .idle)
        transport.onConnectionPhase?(.connected)
        XCTAssertEqual(store.sharing, .idle)
    }
    func testCorruptRegistryAndInvalidCodeDoNotCreateDevices() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayDashboardTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("broken".utf8), forKey: "relay.devices.v2")
        let store = RelayDashboardStore(transport: RelayTransport(pairingSecretProvider: { nil }), defaults: defaults)
        store.acceptCode("not a Relay QR")
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertFalse(store.connected)
        XCTAssertTrue(store.pairingMessage.contains("invalid"))
        store.dismissSuggestions()
        XCTAssertNotNil(defaults.object(forKey: "relay.suggestionsAfter.v1"))
    }
}
