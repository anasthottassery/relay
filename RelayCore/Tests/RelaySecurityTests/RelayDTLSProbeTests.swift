import Foundation
import Network
import XCTest
@testable import RelaySecurity

final class RelayDTLSProbeTests: XCTestCase {
    func testMatchingKeysPreserveDatagramBoundariesAndPayloads() throws {
        let key = Data(repeating: 0x41, count: 32)
        let payloads = [Data([1, 2, 3]), Data((0..<1152).map { UInt8($0 % 251) })]
        let probe = try DTLSProbe(serverKey: key, clientKey: key, payloads: payloads)
        defer { probe.cancel() }
        try probe.start()
        XCTAssertTrue(probe.result.waitForReady())
        XCTAssertTrue(probe.result.waitForPayloads())
        // Datagram arrival order is not part of the transport contract.
        XCTAssertEqual(Set(probe.result.receivedPayloads), Set(payloads))
        XCTAssertEqual(probe.result.receivedPayloads.count, payloads.count)
    }

    func testMismatchedKeysCannotExchangeApplicationData() throws {
        let probe = try DTLSProbe(serverKey: Data(repeating: 0x41, count: 32),
            clientKey: Data(repeating: 0x42, count: 32), payloads: [Data([1, 2, 3])])
        defer { probe.cancel() }
        try probe.start()
        XCTAssertFalse(probe.result.waitForReady())
        XCTAssertTrue(probe.result.receivedPayloads.isEmpty)
    }

    func testInvalidKeyLengthIsRejectedBeforeOpeningSocket() {
        XCTAssertThrowsError(try RelayDTLSParameters.make(preSharedKey: Data(repeating: 1, count: 16)))
    }
}

/// Socket ownership is confined to this queue; result storage is lock-protected.
private final class DTLSProbe: @unchecked Sendable {
    let result: DTLSProbeResult
    private let queue = DispatchQueue(label: "relay.dtls.probe")
    private let listener: NWListener
    private let clientParameters: NWParameters
    private let payloads: [Data]
    private let listenerReady = DispatchSemaphore(value: 0)
    private var server: NWConnection?
    private var client: NWConnection?

    init(serverKey: Data, clientKey: Data, payloads: [Data]) throws {
        result = DTLSProbeResult(expectedPayloads: payloads.count)
        listener = try NWListener(using: RelayDTLSParameters.make(preSharedKey: serverKey))
        clientParameters = try RelayDTLSParameters.make(preSharedKey: clientKey)
        self.payloads = payloads
    }

    func start() throws {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state { self.listenerReady.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.server = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                if case .ready = state, let connection { self?.receive(on: connection) }
            }
            connection.start(queue: self.queue)
        }
        listener.start(queue: queue)
        guard listenerReady.wait(timeout: .now() + 5) == .success else {
            throw ProbeError.listenerDidNotStart
        }
        try queue.sync {
            guard let port = listener.port else { throw ProbeError.listenerDidNotStart }
            let client = NWConnection(host: "127.0.0.1", port: port, using: clientParameters)
            self.client = client
            client.stateUpdateHandler = { [weak self, weak client] state in
                guard let self, let client else { return }
                switch state {
                case .ready:
                    self.result.setReady(true)
                    for payload in self.payloads {
                        client.send(content: payload, completion: .contentProcessed { _ in })
                    }
                case .failed: self.result.setReady(false)
                default: break
                }
            }
            client.start(queue: queue)
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, complete, error in
            guard let self, let connection else { return }
            if let data, complete { self.result.append(data) }
            if error == nil { self.receive(on: connection) }
        }
    }

    func cancel() {
        queue.sync {
            client?.cancel()
            server?.cancel()
            listener.cancel()
        }
    }

    private enum ProbeError: Error { case listenerDidNotStart }
}

private final class DTLSProbeResult: @unchecked Sendable {
    private let lock = NSLock()
    private let readySignal = DispatchSemaphore(value: 0)
    private let payloadSignal = DispatchSemaphore(value: 0)
    private var ready: Bool?
    private var payloads: [Data] = []
    private let expectedPayloads: Int
    init(expectedPayloads: Int) { self.expectedPayloads = expectedPayloads }

    func setReady(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard ready == nil else { return }
        ready = value
        readySignal.signal()
    }
    func append(_ payload: Data) {
        lock.lock()
        defer { lock.unlock() }
        payloads.append(payload)
        if payloads.count == expectedPayloads { payloadSignal.signal() }
    }
    var receivedPayloads: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return payloads
    }
    func waitForReady() -> Bool {
        guard readySignal.wait(timeout: .now() + 3) == .success else { return false }
        lock.lock()
        defer { lock.unlock() }
        return ready == true
    }
    func waitForPayloads() -> Bool { payloadSignal.wait(timeout: .now() + 3) == .success }
}
