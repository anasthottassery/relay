import XCTest
import Network
@testable import Relay

@MainActor final class RelayListenerRecoveryTests: XCTestCase {
    func testListenerRecoversAfterTemporaryBindFailure() async throws {
        let blocker = try NWListener(using: .tcp)
        blocker.newConnectionHandler = { $0.cancel() }
        blocker.start(queue: .main)
        defer { blocker.cancel() }
        try await eventually { if case .ready = blocker.state { return true }; return false }
        let transport = RelayTransport(audioPlayer: RelayAudioPlayer(),
            pairingSecretProvider: { Data(repeating: 0x56, count: 32) }, serverPort: try XCTUnwrap(blocker.port))
        defer { transport.stopServer() }
        var status = ""
        transport.onServerStatus = { status = $0 }
        transport.startServer()
        try await eventually { status.contains("Retrying") }
        blocker.cancel()
        try await eventually { transport.boundServerPort != nil }
    }

    func testStopCancelsPendingAutomaticRetry() async throws {
        let blocker = try NWListener(using: .tcp)
        blocker.newConnectionHandler = { $0.cancel() }
        blocker.start(queue: .main)
        defer { blocker.cancel() }
        try await eventually { if case .ready = blocker.state { return true }; return false }
        var attempts = 0
        let transport = RelayTransport(audioPlayer: RelayAudioPlayer(), pairingSecretProvider: {
            attempts += 1
            return Data(repeating: 0x57, count: 32)
        }, serverPort: try XCTUnwrap(blocker.port))
        defer { transport.stopServer() }
        var status = ""
        transport.onServerStatus = { status = $0 }
        transport.startServer()
        try await eventually { status.contains("Retrying") }
        transport.stopServer()
        blocker.cancel()
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(transport.boundServerPort)
        XCTAssertEqual(status, "Relay listener stopped")
    }

    func testManualRetryWorksAfterAutomaticBudgetIsExhausted() async throws {
        let blocker = try NWListener(using: .tcp)
        blocker.newConnectionHandler = { $0.cancel() }
        blocker.start(queue: .main)
        defer { blocker.cancel() }
        try await eventually { if case .ready = blocker.state { return true }; return false }
        var attempts = 0
        let transport = RelayTransport(audioPlayer: RelayAudioPlayer(), pairingSecretProvider: {
            attempts += 1
            return Data(repeating: 0x58, count: 32)
        }, serverPort: try XCTUnwrap(blocker.port))
        defer { transport.stopServer() }
        var status = ""
        transport.onServerStatus = { status = $0 }
        transport.startServer()
        try await eventually { status.contains("exhausted") }
        XCTAssertEqual(attempts, 4) // initial attempt plus 1/2/4-second retries
        blocker.cancel()
        try await eventually { if case .cancelled = blocker.state { return true }; return false }
        transport.retryServer()
        try await eventually { transport.boundServerPort != nil }
        XCTAssertEqual(attempts, 5)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<1200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Listener did not reach the expected recovery state")
        throw NSError(domain: "RelayListenerRecoveryTests", code: 1)
    }
}
