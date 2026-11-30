import XCTest
import RelayCore
import RelaySecurity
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
    func testBackgroundPreservesEstablishedIdlePausedAndPlayingConnections() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayBackgroundTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        transport.onConnectionPhase?(.connected)
        let sentBefore = transport.currentMetricsSnapshot().counters.sentAudioPackets
        // An idle lock/unlock cycle keeps the peer without starting audio.
        store.setForeground(false)
        store.setForeground(false)
        XCTAssertTrue(store.connected)
        XCTAssertEqual(store.sharing, .idle)
        store.setForeground(true)
        XCTAssertTrue(store.connected)
        XCTAssertEqual(store.sharing, .idle)
        XCTAssertEqual(transport.currentMetricsSnapshot().counters.sentAudioPackets, sentBefore)
        var state = RelayListeningState()
        state.start()
        transport.onListeningState?(state, nil)
        store.setForeground(false)
        XCTAssertTrue(store.connected)
        XCTAssertEqual(store.sharing, .sharing)
        state.pause()
        transport.onListeningState?(state, nil)
        store.setForeground(false)
        store.setForeground(true)
        XCTAssertTrue(store.connected)
        XCTAssertEqual(store.sharing, .paused)
        // Real transport loss still clears connection and sharing state.
        transport.onConnectionPhase?(.disconnected)
        XCTAssertFalse(store.connected)
        XCTAssertEqual(store.sharing, .idle)
        transport.onConnectionPhase?(.connected)
        XCTAssertEqual(store.sharing, .idle)
        store.disconnect()
        XCTAssertFalse(store.connected)
        store.setForeground(false)
    }

    func testBackgroundCancelsIncompleteConnectionAndDismissesDiscoveryUI() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayPendingBackgroundTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        transport.onConnectionPhase?(.connecting)
        store.showQuickConnect = true
        store.showScanner = true
        store.setForeground(false)
        XCTAssertFalse(store.busy)
        XCTAssertFalse(store.connected)
        XCTAssertFalse(store.showQuickConnect)
        XCTAssertFalse(store.showScanner)
        XCTAssertEqual(store.sharing, .idle)
    }

    func testResumeRequiresExplicitActionAndStoredTrustAndCancelClearsIntent() throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let suite = "RelayResumeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let device = RelayDashboardStore.Device(id: id, name: "Previous Mac", trusted: true)
        defaults.set(try JSONEncoder().encode([device]), forKey: "relay.devices.v2")
        defaults.set(id.uuidString, forKey: "relay.previousMac.v1")
        try RelayDeviceIdentity.save(Data(repeating: 0x73, count: 32), for: id)
        defer { try? RelayDeviceIdentity.forget(id) }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults)
        XCTAssertEqual(store.previousDevice?.id, id)
        store.setForeground(true)
        XCTAssertFalse(store.busy)
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        store.resumePrevious()
        XCTAssertTrue(store.busy)
        XCTAssertEqual(store.selected?.id, id)
        store.resumePrevious() // repeated taps cannot replace the attempt
        store.disconnect()
        transport.onConnectionPhase?(.connected) // no queued start survives Cancel
        XCTAssertFalse(store.startingSharing)
        XCTAssertEqual(store.sharing, .idle)
        store.disconnect()
        store.forget(device)
        XCTAssertNil(store.previousDevice)
        store.resumePrevious()
        XCTAssertFalse(store.busy)
        XCTAssertNotNil(store.connectionError)
        store.setForeground(false)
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
