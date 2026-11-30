import XCTest
import Network
import RelayCore
import RelaySecurity
@testable import Relay

@MainActor final class RelaySessionValidationTests: XCTestCase {
    func testSilentAuthenticatedPeerTimesOutAndReleasesSlot() async throws {
        try await verifyRejectedPeerThenReconnect(version: nil, expectedStatus: "timed out")
    }

    func testIncompatiblePeerIsRejectedAndCompatiblePeerCanReconnect() async throws {
        try await verifyRejectedPeerThenReconnect(version: RelayControlMessage.currentProtocolVersion + 1,
                                                 expectedStatus: "incompatible")
    }

    func testRemoteSharingRequiresCurrentSessionAndDeduplicatesRequests() async throws {
        let secret = Data(repeating: 0x72, count: 32)
        let transport = RelayTransport(audioPlayer: RelayAudioPlayer(), pairingSecretProvider: { secret }, serverPort: .any)
        defer { transport.stopServer() }
        var starts = 0
        var complete: ((String?) -> Void)?
        transport.onStartSharingRequest = { callback in starts += 1; complete = callback }
        transport.startServer()
        try await eventually({ "listener" }) { transport.boundServerPort != nil }
        let client = try ValidationTestClient(port: XCTUnwrap(transport.boundServerPort), secret: secret, helloVersion: nil)
        defer { client.stop() }
        try await eventually({ client.state }) { client.state == "ready" }
        client.send(RelayControlMessage(kind: .startSharing, sessionID: UUID()))
        let sessionID = UUID()
        client.send(RelayControlMessage(kind: .hello, requestID: sessionID,
            supportedAudioFormats: RelayAudioFormat.standardCapabilities))
        try await eventually({ "hello" }) { client.acknowledged }
        XCTAssertEqual(starts, 0)
        client.send(RelayControlMessage(kind: .startSharing, sessionID: UUID()))
        let request = RelayControlMessage(kind: .startSharing, sessionID: sessionID)
        client.send(request); client.send(request)
        try await eventually({ "start" }) { starts == 1 }
        complete?("Capture permission denied")
        try await eventually({ "rejection" }) { !client.sharingResults.isEmpty }
        XCTAssertEqual(client.sharingResults.first?.rejectionReason, "Capture permission denied")
        client.send(request)
        try await eventually({ "duplicate" }) { client.sharingResults.count >= 2 }
        XCTAssertEqual(starts, 1)
        client.send(RelayControlMessage(kind: .startSharing, sessionID: sessionID))
        try await eventually({ "retry" }) { starts == 2 }
        complete?(nil)
        try await eventually({ "success" }) { client.sharingResults.contains { $0.rejectionReason == nil } }
        XCTAssertEqual(starts, 2)
    }

    private func verifyRejectedPeerThenReconnect(version: UInt16?, expectedStatus: String) async throws {
        let secret = Data(repeating: 0x43, count: 32)
        let transport = RelayTransport(audioPlayer: RelayAudioPlayer(), pairingSecretProvider: { secret }, serverPort: .any)
        defer { transport.stopServer() }
        var status = ""
        var peerReady = false
        transport.onPeerReady = { peerReady = $0 }
        var serverStatus = ""
        transport.onServerStatus = { serverStatus = $0 }
        transport.onConnectionStatus = { status = $0 }
        transport.startServer()
        try await eventually({ "listener: \(serverStatus)" }) { transport.boundServerPort != nil }
        let port = try XCTUnwrap(transport.boundServerPort)
        let rejected = try ValidationTestClient(port: port, secret: secret, helloVersion: version)
        defer { rejected.stop() }
        try await eventually({ "rejection: \(status); closed=\(rejected.closed); state=\(rejected.state)" }) { rejected.closed && status.contains(expectedStatus) }
        XCTAssertFalse(rejected.acknowledged)
        XCTAssertFalse(peerReady)
        let compatible = try ValidationTestClient(port: port, secret: secret,
            helloVersion: RelayControlMessage.currentProtocolVersion)
        defer { compatible.stop() }
        try await eventually({ "reconnect: \(status); state=\(compatible.state)" }) { compatible.acknowledged }
        XCTAssertFalse(compatible.closed)
    }

    private func eventually(_ detail: () -> String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Session did not reach the expected state within eight seconds: \(detail())")
        throw NSError(domain: "RelaySessionValidationTests", code: 1)
    }
}

@MainActor private final class ValidationTestClient {
    private let connection: NWConnection
    private var decoder = RelayStreamDecoder()
    private(set) var acknowledged = false
    private(set) var closed = false
    private(set) var state = "setup"
    private(set) var sharingResults: [RelayControlMessage] = []
    init(port: NWEndpoint.Port, secret: Data, helloVersion: UInt16?) throws {
        connection = NWConnection(host: "127.0.0.1", port: port, using: try RelayTLSParameters.make(preSharedKey: secret))
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.state = String(describing: state)
                switch state {
                case .ready:
                    if let helloVersion,
                       let payload = try? RelayControlCodec.encode(RelayControlMessage(kind: .hello, protocolVersion: helloVersion,
                            supportedAudioFormats: RelayAudioFormat.standardCapabilities)) {
                        let packet = RelayPacket(type: .control, sequence: 0, payload: payload)
                        var frames = RelayFramer.frame(RelayPacketCodec.encode(packet))
                        if helloVersion != RelayControlMessage.currentProtocolVersion,
                           let valid = try? RelayControlCodec.encode(RelayControlMessage(kind: .hello)) {
                            // A later valid frame in the rejected read must not
                            // resurrect the peer slot or publish ready UI state.
                            frames.append(RelayFramer.frame(RelayPacketCodec.encode(
                                RelayPacket(type: .control, sequence: 1, payload: valid))))
                        }
                        self.connection.send(content: frames, completion: .contentProcessed { _ in })
                    }
                case .failed, .cancelled: self.closed = true
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive()
    }
    func send(_ message: RelayControlMessage) {
        guard let payload = try? RelayControlCodec.encode(message) else { return }
        connection.send(content: RelayFramer.frame(RelayPacketCodec.encode(
            RelayPacket(type: .control, sequence: 1, payload: payload))), completion: .contentProcessed { _ in })
    }
    func stop() { connection.cancel() }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let data {
                    for frame in self.decoder.append(data) {
                        if let packet = RelayPacketCodec.decode(frame),
                           let message = try? RelayControlCodec.decode(packet.payload) {
                            if message.kind == .helloAck { self.acknowledged = true }
                            if message.kind == .sharingStartResult { self.sharingResults.append(message) }
                        }
                    }
                }
                if complete || error != nil { self.closed = true }
                else { self.receive() }
            }
        }
    }
}
