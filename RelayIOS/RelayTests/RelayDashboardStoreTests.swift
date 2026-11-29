import XCTest
import RelayCore
import Network
@testable import Relay

@MainActor final class RelayDashboardStoreTests: XCTestCase {
    func testUnrecognizedPeerOpensScannerWithoutAttemptingTransport() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayDashboardTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var credentialReads = 0
        let transport = RelayTransport(pairingSecretProvider: {
            credentialReads += 1
            return Data(repeating: 1, count: 32)
        })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        let peer = RelayDiscoveredPeer(endpoint: .service(name: "Unrecognized Mac", type: "_relay-audio._tcp", domain: "local.", interface: nil))
        store.connectLegacy(peer)
        XCTAssertTrue(store.showScanner)
        XCTAssertFalse(store.busy)
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        XCTAssertEqual(credentialReads, 0)
        store.cancelScanner()
        transport.onConnectionPhase?(.connected)
        store.connectLegacy(peer)
        XCTAssertFalse(store.showScanner)
        XCTAssertTrue(store.connected)
    }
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
    func testBackgroundKeepsActivePlaybackButExplainsIdleDisconnect() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayBackgroundTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        transport.onConnectionPhase?(.connected)
        var state = RelayListeningState()
        state.start()
        transport.onListeningState?(state, nil)
        store.setForeground(false)
        XCTAssertTrue(store.connected)
        XCTAssertEqual(store.sharing, .sharing)
        XCTAssertNil(store.backgroundDisconnectNotice)
        state.pause()
        transport.onListeningState?(state, nil)
        store.setForeground(false)
        XCTAssertFalse(store.connected)
        XCTAssertEqual(store.sharing, .idle)
        XCTAssertTrue(store.statusDetail.contains("background"))
        store.setForeground(false)
        XCTAssertNotNil(store.backgroundDisconnectNotice)
        XCTAssertNil(store.connectionError)
        transport.onConnectionPhase?(.connected)
        XCTAssertNil(store.backgroundDisconnectNotice)
        XCTAssertEqual(store.sharing, .idle)
        store.setForeground(false)
        XCTAssertFalse(store.connected)
        XCTAssertNotNil(store.backgroundDisconnectNotice)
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
