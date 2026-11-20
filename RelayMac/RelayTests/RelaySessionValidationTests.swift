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
    func stop() { connection.cancel() }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let data {
                    for frame in self.decoder.append(data) {
                        if let packet = RelayPacketCodec.decode(frame),
                           let message = try? RelayControlCodec.decode(packet.payload), message.kind == .helloAck {
                            self.acknowledged = true
                        }
                    }
                }
                if complete || error != nil { self.closed = true }
                else { self.receive() }
            }
        }
    }
}
