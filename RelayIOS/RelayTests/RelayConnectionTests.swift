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
                    guard let self, self.replyToHello else { return nil }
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
                              let message = try? RelayControlCodec.decode(packet.payload), message.kind == .hello,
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
