import XCTest
import Network
import RelayCore
import RelaySecurity
@testable import Relay

@MainActor final class RelayConnectionTests: XCTestCase {
    func testMissingPairingDoesNotLeaveUIConnecting() {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let transport = RelayTransport(pairingSecretProvider: { nil })
        var status = ""
        transport.onConnectionStatus = { status = $0 }
        transport.connect(to: .hostPort(host: "127.0.0.1", port: 9))
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        XCTAssertTrue(transport.connectionPhase.canConnect)
        XCTAssertTrue(status.contains("Pair"))
    }

    func testCancelValidationThenReconnectAuthenticatesAgain() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let secret = Data(repeating: 0x67, count: 32)
        let server = try ConnectionTestServer(secret: secret)
        defer { server.stop() }
        try await eventually { server.port != nil }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try XCTUnwrap(server.port))
        let transport = RelayTransport(pairingSecretProvider: { secret })
        defer { transport.disconnect() }
        var phases: [RelayConnectionPhase] = []
        transport.onConnectionPhase = { phases.append($0) }
        transport.connect(to: endpoint)
        try await eventually { transport.connectionPhase == .validating }
        transport.disconnect()
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        server.replyToHello = true
        transport.connect(to: endpoint)
        try await eventually { transport.connectionPhase == .connected }
        // A repeated tap must not replace the authenticated connection.
        let count = phases.count
        transport.connect(to: endpoint)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(phases.count, count)
        XCTAssertEqual(transport.connectionPhase, .connected)
        XCTAssertEqual(phases.filter { $0 == .connecting }.count, 2)
    }

    func testIncompatiblePeerReturnsToActionableDisconnectedState() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let secret = Data(repeating: 0x68, count: 32)
        let server = try ConnectionTestServer(secret: secret)
        server.replyToHello = true
        server.version = RelayControlMessage.currentProtocolVersion + 1
        defer { server.stop() }
        try await eventually { server.port != nil }
        let transport = RelayTransport(pairingSecretProvider: { secret })
        defer { transport.disconnect() }
        var status = ""
        transport.onConnectionStatus = { status = $0 }
        transport.connect(to: .hostPort(host: "127.0.0.1", port: try XCTUnwrap(server.port)))
        try await eventually { status.contains("incompatible") }
        XCTAssertEqual(transport.connectionPhase, .disconnected)
    }

    func testIdleControlSnapshotAndStaleDisconnectCannotAffectNewSession() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let secret = Data(repeating: 0x70, count: 32)
        let server = try ConnectionTestServer(secret: secret)
        server.replyToHello = true
        defer { server.stop() }
        try await eventually { server.port != nil }
        let transport = RelayTransport(pairingSecretProvider: { secret })
        defer { transport.disconnect() }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try XCTUnwrap(server.port))
        transport.connect(to: endpoint)
        try await eventually { transport.connectionPhase == .connected }
        let first = RelayConnectionControlSnapshot.read()
        XCTAssertEqual(first.status(), "Connected")
        XCTAssertEqual(transport.listeningState.phase, .stopped)
        try transport.disconnect(sessionID: XCTUnwrap(first.sessionID))
        XCTAssertNil(RelayConnectionControlSnapshot.read().sessionID)
        transport.connect(to: endpoint)
        try await eventually { transport.connectionPhase == .connected }
        XCTAssertNotEqual(RelayConnectionControlSnapshot.read().sessionID, first.sessionID)
        XCTAssertThrowsError(try transport.disconnect(sessionID: first.sessionID!))
        XCTAssertEqual(transport.connectionPhase, .connected)
    }

    func testMacSharingRequiresExplicitRequestAndReportsFailure() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let secret = Data(repeating: 0x71, count: 32)
        let server = try ConnectionTestServer(secret: secret)
        server.replyToHello = true
        server.sharingStartError = "Capture permission denied"
        defer { server.stop() }
        try await eventually { server.port != nil }
        let transport = RelayTransport(pairingSecretProvider: { secret })
        defer { transport.disconnect() }
        var results: [String?] = []
        transport.onSharingStartResult = { results.append($0) }
        XCTAssertFalse(transport.requestMacSharing())
        transport.connect(to: .hostPort(host: "127.0.0.1", port: try XCTUnwrap(server.port)))
        try await eventually { transport.connectionPhase == .connected }
        transport.applicationBecameActive()
        XCTAssertTrue(server.sharingRequests.isEmpty)
        XCTAssertTrue(transport.requestMacSharing())
        XCTAssertFalse(transport.requestMacSharing())
        try await eventually { !results.isEmpty }
        XCTAssertEqual(results[0], "Capture permission denied")
        XCTAssertEqual(server.sharingRequests.count, 1)
        XCTAssertEqual(transport.connectionPhase, .connected)
        XCTAssertEqual(transport.listeningState.phase, .stopped)
        server.replyToSharing = false
        XCTAssertTrue(transport.requestMacSharing())
        transport.disconnect()
        XCTAssertEqual(results.count, 2)
        XCTAssertNotNil(results[1])
    }

    func testExplicitResumeReconnectsAuthenticatesThenRequestsSharingOnce() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let secret = Data(repeating: 0x74, count: 32)
        let id = UUID()
        try RelayDeviceIdentity.save(secret, for: id)
        defer { try? RelayDeviceIdentity.forget(id) }
        let server = try ConnectionTestServer(secret: secret)
        server.replyToHello = true; server.deviceID = id
        defer { server.stop() }
        try await eventually { server.port != nil }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try XCTUnwrap(server.port))
        let suite = "RelayResumeIntegration." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let device = RelayDashboardStore.Device(id: id, name: "Test Mac", trusted: true)
        defaults.set(try JSONEncoder().encode([device]), forKey: "relay.devices.v2")
        defaults.set(id.uuidString, forKey: "relay.previousMac.v1")
        let transport = RelayTransport(pairingSecretProvider: { nil })
        let store = RelayDashboardStore(transport: transport, defaults: defaults, endpointForDevice: { _ in endpoint })
        defer { store.disconnect(); store.setForeground(false) }
        store.setForeground(true)
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        XCTAssertTrue(server.sharingRequests.isEmpty)
        store.resumePrevious(); store.resumePrevious()
        try await eventually { store.connected && server.sharingRequests.count == 1 && !store.startingSharing }
        XCTAssertEqual(transport.authenticatedDeviceID, id)
        XCTAssertEqual(server.sharingRequests.first?.sessionID?.uuidString, RelayConnectionControlSnapshot.read().sessionID)
        // A successful start acknowledgement alone is not proof of audio playback.
        XCTAssertEqual(store.sharing, .idle)
        store.disconnect()
        store.setForeground(false); store.setForeground(true)
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        XCTAssertEqual(server.sharingRequests.count, 1)
    }

    func testControlResumeWithoutForegroundWaitsForAcknowledgementAndMediaReadiness() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        try await eventually { fixture.server.port != nil }
        var completed = false
        let operation = Task {
            try await fixture.store.resumeFromControl(timeout: .seconds(3))
            completed = true
        }
        defer { operation.cancel() }
        try await eventually {
            fixture.store.connected && fixture.server.sharingRequests.count == 1 && fixture.sharingAcknowledged
        }
        XCTAssertEqual(fixture.transport.authenticatedDeviceID, fixture.id)
        XCTAssertTrue(fixture.store.isControlResumePending)
        XCTAssertFalse(completed, "A successful Mac acknowledgement does not prove playback is ready")
        XCTAssertTrue(fixture.store.startingSharing)
        XCTAssertFalse(fixture.store.showScanner)
        XCTAssertFalse(fixture.store.showQuickConnect)
        fixture.store.setForeground(false)
        XCTAssertTrue(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .connected)

        // The TLS/Hello/start request above is real loopback transport. These
        // callbacks test the coordinator boundary, not actual device playback.
        fixture.transport.onMacAudioStreamState?(true, nil)
        XCTAssertTrue(fixture.store.isControlResumePending, "Media readiness also requires playing state")
        var listening = RelayListeningState()
        listening.start()
        fixture.transport.onListeningState?(listening, nil)
        try await operation.value
        XCTAssertTrue(completed)
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.store.sharing, .sharing)
        XCTAssertEqual(fixture.server.sharingRequests.count, 1)
    }

    func testBackgroundPreservesControlResumeDuringHelloValidation() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        fixture.server.replyToHello = false
        try await eventually { fixture.server.port != nil }
        let operation = Task { try await fixture.store.resumeFromControl(timeout: .seconds(3)) }
        defer { operation.cancel() }
        try await eventually { fixture.transport.connectionPhase == .validating }
        fixture.store.setForeground(false)
        fixture.store.setForeground(false)
        XCTAssertTrue(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .validating)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
        operation.cancel()
        do { try await operation.value; XCTFail("Cancellation must end the explicit request") }
        catch is CancellationError {}
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
    }

    func testRepeatedControlResumeDoesNotReplaceThePendingAttempt() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        fixture.server.replyToHello = false
        try await eventually { fixture.server.port != nil }
        let first = Task { try await fixture.store.resumeFromControl(timeout: .seconds(3)) }
        defer { first.cancel() }
        try await eventually { fixture.transport.connectionPhase == .validating }
        do {
            try await fixture.store.resumeFromControl(timeout: .milliseconds(100))
            XCTFail("A duplicate request must not take ownership of the existing attempt")
        } catch RelayControlResumeError.busy {}
        XCTAssertTrue(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .validating)
        XCTAssertEqual(fixture.store.selected?.id, fixture.id)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
        first.cancel()
        do { try await first.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
    }

    func testControlResumeCannotDisplaceAManualConnectionAttempt() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        fixture.server.replyToHello = false
        try await eventually { fixture.server.port != nil }
        fixture.store.setForeground(true)
        fixture.store.resumePrevious()
        try await eventually { fixture.transport.connectionPhase == .validating }
        do {
            try await fixture.store.resumeFromControl(timeout: .milliseconds(100))
            XCTFail("Control Center must preserve the user's in-flight selection")
        } catch RelayControlResumeError.busy {}
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .validating)
        XCTAssertEqual(fixture.store.selected?.id, fixture.id)
        // The exemption is scoped to control operations, not all connections.
        fixture.store.setForeground(false)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
    }

    func testControlResumeTimesOutAndClearsAuthorization() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        fixture.server.replyToHello = false
        try await eventually { fixture.server.port != nil }
        do {
            try await fixture.store.resumeFromControl(timeout: .milliseconds(150))
            XCTFail("An unavailable Hello response must not leave the intent pending")
        } catch RelayControlResumeError.timedOut {}
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
        XCTAssertFalse(fixture.store.startingSharing)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
        fixture.transport.onConnectionPhase?(.connected)
        XCTAssertFalse(fixture.store.startingSharing, "A late callback cannot revive expired Start authorization")
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
    }

    func testCancellingAfterSharingAcknowledgementRejectsLateReadiness() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        try await eventually { fixture.server.port != nil }
        let operation = Task { try await fixture.store.resumeFromControl(timeout: .seconds(3)) }
        defer { operation.cancel() }
        try await eventually {
            fixture.store.connected && fixture.server.sharingRequests.count == 1 && fixture.sharingAcknowledged
        }
        operation.cancel()
        do { try await operation.value; XCTFail("Expected cancellation before media readiness") }
        catch is CancellationError {}
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
        fixture.transport.onMacAudioStreamState?(true, nil)
        var listening = RelayListeningState()
        listening.start()
        fixture.transport.onListeningState?(listening, nil)
        XCTAssertEqual(fixture.store.sharing, .idle)
        XCTAssertFalse(fixture.store.startingSharing)
        XCTAssertEqual(fixture.server.sharingRequests.count, 1)
    }

    func testControlResumeRejectsMismatchedAuthenticatedIdentity() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        fixture.server.deviceID = UUID()
        try await eventually { fixture.server.port != nil }
        do {
            try await fixture.store.resumeFromControl(timeout: .seconds(3))
            XCTFail("A matching TLS key does not authorize a different Mac identity")
        } catch RelayControlResumeError.failed(let message) {
            XCTAssertTrue(message.contains("identity"))
        }
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
    }

    func testControlResumeRejectsRevokedTrustBeforeConnecting() async throws {
        let fixture = try ControlResumeFixture(trusted: false)
        defer { fixture.close() }
        do {
            try await fixture.store.resumeFromControl(timeout: .milliseconds(100))
            XCTFail("A saved device and key are insufficient when trust was revoked")
        } catch RelayControlResumeError.noPreviousDevice {}
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
    }

    func testControlResumeRejectsMissingCredentialBeforeConnecting() async throws {
        let fixture = try ControlResumeFixture()
        defer { fixture.close() }
        try RelayDeviceIdentity.forget(fixture.id)
        do {
            try await fixture.store.resumeFromControl(timeout: .milliseconds(100))
            XCTFail("A trusted row without its pairing credential must require pairing again")
        } catch RelayControlResumeError.noPreviousDevice {}
        XCTAssertFalse(fixture.store.isControlResumePending)
        XCTAssertEqual(fixture.transport.connectionPhase, .disconnected)
        XCTAssertTrue(fixture.server.sharingRequests.isEmpty)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for transport state")
        throw NSError(domain: "RelayConnectionTests", code: 1)
    }

    func testIdentityBoundConnectionRejectsWrongMacAndAcceptsMatchingMac() async throws {
        let original = RelayActivityActions.apply
        defer { RelayActivityActions.apply = original }
        let id = UUID()
        let secret = Data(repeating: 0x69, count: 32)
        try RelayDeviceIdentity.save(secret, for: id)
        defer { try? RelayDeviceIdentity.forget(id) }
        let server = try ConnectionTestServer(secret: secret)
        server.replyToHello = true
        server.deviceID = UUID()
        defer { server.stop() }
        try await eventually { server.port != nil }
        let transport = RelayTransport(pairingSecretProvider: { XCTFail("Identity path must not use legacy secret"); return nil })
        defer { transport.disconnect() }
        var status = ""
        transport.onConnectionStatus = { status = $0 }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try XCTUnwrap(server.port))
        transport.connect(to: endpoint, deviceID: id)
        try await eventually { status.contains("identity did not match") }
        XCTAssertEqual(transport.connectionPhase, .disconnected)
        server.deviceID = id
        transport.connect(to: endpoint, deviceID: id)
        try await eventually { transport.connectionPhase == .connected }
        XCTAssertEqual(transport.authenticatedDeviceID, id)
    }
}

@MainActor private final class ControlResumeFixture {
    var sharingAcknowledged = false
    let id = UUID()
    let suite = "RelayControlResumeTests." + UUID().uuidString
    let defaults: UserDefaults
    let server: ConnectionTestServer
    let transport: RelayTransport
    let store: RelayDashboardStore
    private let originalActivityAction: ((String, Bool) throws -> Void)?

    init(trusted: Bool = true) throws {
        originalActivityAction = RelayActivityActions.apply
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let secret = Data(repeating: 0x75, count: 32)
        try RelayDeviceIdentity.save(secret, for: id)
        let server = try ConnectionTestServer(secret: secret)
        self.server = server
        server.replyToHello = true
        server.deviceID = id
        let device = RelayDashboardStore.Device(id: id, name: "Control Test Mac", trusted: trusted)
        defaults.set(try JSONEncoder().encode([device]), forKey: "relay.devices.v2")
        defaults.set(id.uuidString, forKey: "relay.previousMac.v1")
        transport = RelayTransport(pairingSecretProvider: {
            XCTFail("Identity-bound recovery must not use legacy credentials")
            return nil
        })
        store = RelayDashboardStore(transport: transport, defaults: defaults, endpointForDevice: { _ in
            guard let port = server.port else {
                XCTFail("Wait for the loopback listener before starting the connection")
                return .hostPort(host: "127.0.0.1", port: 9)
            }
            return .hostPort(host: "127.0.0.1", port: port)
        })
        let onResult = transport.onSharingStartResult
        transport.onSharingStartResult = { [weak self] error in
            onResult?(error)
            self?.sharingAcknowledged = error == nil
        }
    }

    func close() {
        store.disconnect()
        store.setForeground(false)
        server.stop()
        defaults.removePersistentDomain(forName: suite)
        try? RelayDeviceIdentity.forget(id)
        RelayActivityActions.apply = originalActivityAction
    }
}

@MainActor private final class ConnectionTestServer {
    private let listener: NWListener
    private var peers: [ConnectionTestPeer] = []
    private(set) var port: NWEndpoint.Port?
    var replyToHello = false
    var version = RelayControlMessage.currentProtocolVersion
    var deviceID: UUID?
    var sharingRequests: [RelayControlMessage] = []
    var sharingStartError: String?
    var replyToSharing = true
    init(secret: Data) throws {
        listener = try NWListener(using: RelayTLSParameters.make(preSharedKey: secret))
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                if case .ready = state { self?.port = self?.listener.port }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                guard let self else { connection.cancel(); return }
                let peer = ConnectionTestPeer(connection: connection) { [weak self] hello in
                    guard let self else { return nil }
                    if hello.kind == .startSharing {
                        self.sharingRequests.append(hello)
                        guard self.replyToSharing else { return nil }
                        return RelayControlMessage(kind: .sharingStartResult, requestID: hello.requestID,
                            rejectionReason: self.sharingStartError, sessionID: hello.sessionID)
                    }
                    guard hello.kind == .hello, self.replyToHello else { return nil }
                    return RelayControlMessage(kind: .helloAck, protocolVersion: self.version,
                        requestID: hello.requestID, deviceName: "Test Mac", deviceID: self.deviceID,
                        supportedAudioFormats: RelayAudioFormat.standardCapabilities)
                }
                self.peers.append(peer)
                peer.start()
            }
        }
        listener.start(queue: .main)
    }
    func stop() { listener.cancel(); peers.forEach { $0.stop() }; peers.removeAll() }
}

@MainActor private final class ConnectionTestPeer {
    private let connection: NWConnection
    private var decoder = RelayStreamDecoder()
    private let reply: (RelayControlMessage) -> RelayControlMessage?
    init(connection: NWConnection, reply: @escaping (RelayControlMessage) -> RelayControlMessage?) {
        self.connection = connection; self.reply = reply
    }
    func start() { connection.start(queue: .main); receive() }
    func stop() { connection.cancel() }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let data {
                    for encoded in self.decoder.append(data) {
                        guard let packet = RelayPacketCodec.decode(encoded), packet.type == .control,
                              let message = try? RelayControlCodec.decode(packet.payload),
                              let response = self.reply(message), let payload = try? RelayControlCodec.encode(response) else { continue }
                        let answer = RelayPacket(type: .control, sequence: 0, payload: payload)
                        self.connection.send(content: RelayFramer.frame(RelayPacketCodec.encode(answer)), completion: .contentProcessed { _ in })
                    }
                }
                if !complete && error == nil { self.receive() }
            }
        }
    }
}
