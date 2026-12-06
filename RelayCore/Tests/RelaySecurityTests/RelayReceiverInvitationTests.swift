import XCTest
import Network
@testable import RelaySecurity

@MainActor final class RelayReceiverInvitationTests: XCTestCase {
    func testProofBindsHostReceiverAndFreshChallenge() {
        let host = UUID(), receiver = UUID(), nonce = UUID()
        let key = Data(repeating: 0x41, count: 32)
        let request = RelayInvitationMessage(kind: .request, receiverID: receiver, challenge: nonce,
            hostID: host, proof: RelayInvitationMessage.signature(receiverID: receiver, challenge: nonce, hostID: host, key: key))
        XCTAssertTrue(request.isValidRequest(receiverID: receiver, challenge: nonce, keys: [host: key]))
        XCTAssertFalse(request.isValidRequest(receiverID: receiver, challenge: UUID(), keys: [host: key]))
        XCTAssertFalse(request.isValidRequest(receiverID: UUID(), challenge: nonce, keys: [host: key]))
        XCTAssertFalse(request.isValidRequest(receiverID: receiver, challenge: nonce, keys: [UUID(): key]))
        XCTAssertFalse(request.isValidRequest(receiverID: receiver, challenge: nonce, keys: [host: Data(repeating: 0x42, count: 32)]))
    }

    func testPairedMacCanInviteReceiverWithMultiplePairedKeys() async throws {
        let host = UUID(), otherHost = UUID(), receiver = UUID()
        let key = Data(repeating: 0x43, count: 32)
        var invited: [UUID] = []
        let server = RelayReceiverInvitationServer(receiverID: receiver, name: "Test iPhone",
            keys: [host: key, otherHost: Data(repeating: 0x44, count: 32)],
            canAccept: { $0 == host }, accepted: { invited.append($0) })
        defer { server.stop() }
        try server.start(advertise: false)
        try await eventually { server.port != nil }
        let client = RelayReceiverInvitationClient()
        defer { client.cancel() }
        var result: Bool?
        try client.connect(to: .hostPort(host: "127.0.0.1", port: XCTUnwrap(server.port)),
            receiverID: receiver, hostID: host, key: key) { result = $0 }
        try await eventually { result != nil }
        XCTAssertEqual(result, true)
        try await eventually { invited.count == 1 }
        XCTAssertEqual(invited, [host])
        XCTAssertNil(server.port) // Invitation consumes availability; no second invitation.
    }

    func testWrongPairingKeyAndBusyReceiverNeverConnect() async throws {
        for busy in [false, true] {
            let host = UUID(), receiver = UUID(), key = Data(repeating: 0x45, count: 32)
            var invitations = 0
            let server = RelayReceiverInvitationServer(receiverID: receiver, name: "Test iPhone",
                keys: [host: key], canAccept: { _ in !busy }, accepted: { _ in invitations += 1 })
            defer { server.stop() }
            try server.start(advertise: false)
            try await eventually { server.port != nil }
            let client = RelayReceiverInvitationClient()
            defer { client.cancel() }
            var result: Bool?
            try client.connect(to: .hostPort(host: "127.0.0.1", port: XCTUnwrap(server.port)),
                receiverID: receiver, hostID: host, key: busy ? key : Data(repeating: 0x46, count: 32)) { result = $0 }
            try await eventually { result != nil }
            XCTAssertEqual(result, false)
            XCTAssertEqual(invitations, 0)
        }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Invitation did not finish within ten seconds")
        throw NSError(domain: "RelayInvitationTests", code: 1)
    }
}
