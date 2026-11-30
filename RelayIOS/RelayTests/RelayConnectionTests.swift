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
