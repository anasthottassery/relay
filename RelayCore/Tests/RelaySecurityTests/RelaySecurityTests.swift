import Foundation
import Network
import Testing
import XCTest
@testable import RelaySecurity

struct RelaySecurityTests {
    @Test func qrAndManualInputPreserveTheFullPairingSecret() throws {
        let secret = Data((0..<32).map(UInt8.init))
        let qr = try #require(RelayPairingSecretStore.qrPayload(for: secret))
        #expect(RelayPairingSecretStore.parsePairingInput(qr) == secret)
        #expect(RelayPairingSecretStore.parsePairingInput("\n" + qr + "\n") == secret)
        #expect(RelayPairingSecretStore.parsePairingInput(RelayPairingSecretStore.pairingCode(for: secret)!) == secret)
        #expect(RelayPairingSecretStore.qrPayload(for: Data([1])) == nil)
    }
    @Test func unrelatedOrMalformedQRDoesNotBecomeTrustMaterial() {
        let hex = String(repeating: "A", count: 64)
        for value in ["https://example.com/" + hex, "relay-pair:v2:" + hex,
                      "relay-pair:v1:" + hex + "&host=evil", "relay-pair:v1:ABCD",
                      String(repeating: " ", count: 300) + hex] {
            #expect(RelayPairingSecretStore.parsePairingInput(value) == nil)
        }
    }
    @Test func pairingCodeRoundTripsAndAcceptsVisualSeparators() {
        let secret = Data((0..<RelayPairingSecretStore.secretLength).map(UInt8.init))
        let code = RelayPairingSecretStore.pairingCode(for: secret)

        #expect(code != nil)
        #expect(RelayPairingSecretStore.parsePairingCode(code ?? "") == secret)
        #expect(RelayPairingSecretStore.parsePairingCode(code?.replacingOccurrences(of: "-", with: " ") ?? "") == secret)
    }

    @Test func pairingCodeRejectsWrongLengthAndNonHexCharacters() {
        #expect(RelayPairingSecretStore.parsePairingCode("ABCD") == nil)
        #expect(RelayPairingSecretStore.parsePairingCode(String(repeating: "G", count: 64)) == nil)
        #expect(RelayPairingSecretStore.parsePairingCode(String(repeating: "A", count: 63)) == nil)
    }

    @Test func tlsParametersRejectIncorrectSecretLength() {
        #expect(throws: RelayPairingSecretError.invalidSecretLength) {
            try RelayTLSParameters.make(preSharedKey: Data(repeating: 0, count: 16))
        }
    }

    @Test func tlsParametersBuildFromAValidSecret() throws {
        _ = try RelayTLSParameters.make(
            preSharedKey: Data(repeating: 0xA5, count: RelayPairingSecretStore.secretLength)
        )
    }
}

final class RelayTLSHandshakeTests: XCTestCase {
    func testMatchingPairingSecretsCompleteTLSHandshake() throws {
        let secret = Data(repeating: 0x5A, count: RelayPairingSecretStore.secretLength)
        XCTAssertTrue(try performHandshake(serverSecret: secret, clientSecret: secret))
    }

    func testMismatchedPairingSecretsFailTLSHandshake() throws {
        let serverSecret = Data(repeating: 0x5A, count: RelayPairingSecretStore.secretLength)
        let clientSecret = Data(repeating: 0xA5, count: RelayPairingSecretStore.secretLength)
        XCTAssertFalse(try performHandshake(serverSecret: serverSecret, clientSecret: clientSecret))
    }

    private func performHandshake(serverSecret: Data, clientSecret: Data) throws -> Bool {
        let queue = DispatchQueue(label: "relay.security.tests.tls")
        let listenerReady = HandshakeResult()
        let clientReady = HandshakeResult()
        let acceptedConnection = TLSConnectionHolder()

        let listener = try NWListener(
            using: RelayTLSParameters.make(preSharedKey: serverSecret)
        )
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                listenerReady.complete(true)
            case .failed, .cancelled:
                listenerReady.complete(false)
            default:
                break
            }
        }
        listener.newConnectionHandler = { connection in
            acceptedConnection.retain(connection)
            connection.start(queue: queue)
        }
        listener.start(queue: queue)

        defer {
            acceptedConnection.cancel()
            listener.cancel()
        }

        guard let ready = listenerReady.wait(timeout: .now() + 5) else {
            throw TLSHandshakeTestError.timedOut
        }
        guard ready, let port = listener.port else {
            throw TLSHandshakeTestError.listenerDidNotStart
        }
        let client = NWConnection(
            to: .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: port),
            using: try RelayTLSParameters.make(preSharedKey: clientSecret)
        )
        client.stateUpdateHandler = { state in
            switch state {
            case .ready:
                clientReady.complete(true)
            case .failed, .cancelled:
                clientReady.complete(false)
            default:
                break
            }
        }
        client.start(queue: queue)
        defer { client.cancel() }

        // Wrong PSKs can remain in a non-ready Network.framework state instead
        // of reporting `.failed` promptly. Readiness within this short bounded
        // deadline is the success condition; timeout therefore means rejection.
        return clientReady.wait(timeout: .now() + 2) ?? false
    }
}

private final class HandshakeResult: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var value: Bool?

    func complete(_ result: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard value == nil else { return }
        value = result
        semaphore.signal()
    }

    func wait(timeout: DispatchTime) -> Bool? {
        guard semaphore.wait(timeout: timeout) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class TLSConnectionHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NWConnection?

    func retain(_ connection: NWConnection) {
        lock.lock()
        self.connection = connection
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let connection = self.connection
        self.connection = nil
        lock.unlock()
        connection?.cancel()
    }
}

private enum TLSHandshakeTestError: Error {
    case timedOut
    case listenerDidNotStart
}
