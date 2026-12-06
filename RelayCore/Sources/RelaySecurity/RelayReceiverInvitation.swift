import Foundation
import Network
import CryptoKit

/// This is an invitation to establish the existing iPhone -> Mac TLS session,
/// never an audio-start command. Discovery metadata is not proof of trust.
public enum RelayReceiverDiscovery {
    public static let serviceType = "_relay-recv._tcp"
    public static func identity(defaults: UserDefaults = .standard) -> UUID {
        if let text = defaults.string(forKey: "relay.receiverIdentity.v1"), let id = UUID(uuidString: text) { return id }
        let id = UUID(); defaults.set(id.uuidString, forKey: "relay.receiverIdentity.v1"); return id
    }
}

struct RelayInvitationMessage: Codable, Sendable {
    enum Kind: String, Codable { case challenge, request, accepted }
    var version = 1
    var kind: Kind
    var receiverID: UUID
    var challenge: UUID
    var hostID: UUID?
    var proof: Data?

    static func signature(receiverID: UUID, challenge: UUID, hostID: UUID, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: payload(receiverID, challenge, hostID), using: SymmetricKey(data: key)))
    }
    func isValidRequest(receiverID: UUID, challenge: UUID, keys: [UUID: Data]) -> Bool {
        guard version == 1, kind == .request, self.receiverID == receiverID,
              self.challenge == challenge, let hostID, let key = keys[hostID], let proof else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(proof,
            authenticating: Self.payload(receiverID, challenge, hostID), using: SymmetricKey(data: key))
    }
    private static func payload(_ receiver: UUID, _ challenge: UUID, _ host: UUID) -> Data {
        Data(("Relay invitation v1|" + receiver.uuidString + "|" + challenge.uuidString + "|" + host.uuidString).utf8)
    }
}

/// Bounded framed JSON on authenticated TLS, with one short deadline per channel.
@MainActor private final class InvitationChannel {
    let connection: NWConnection
    var onReady: (() -> Void)?
    var onMessage: ((RelayInvitationMessage) -> Void)?
    var onEnd: (() -> Void)?
    private var bytes = Data()
    private var ended = false
    private var timeout: Task<Void, Never>?
    init(_ connection: NWConnection) { self.connection = connection }
    deinit { timeout?.cancel(); connection.cancel() }
    func start() {
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            self?.stop()
        }
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                switch state {
                case .ready: self.onReady?(); self.receive()
                case .failed, .cancelled: self.stop()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }
    func send(_ message: RelayInvitationMessage, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        guard !ended, let payload = try? JSONEncoder().encode(message), payload.count <= 2048 else {
            completion?(false); return
        }
        let n = UInt32(payload.count)
        let header = Data([UInt8((n >> 24) & 255), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)])
        connection.send(content: header + payload, completion: .contentProcessed { error in
            Task { @MainActor in completion?(error == nil) }
        })
    }
    func stop() {
        guard !ended else { return }
        ended = true; timeout?.cancel(); timeout = nil; connection.cancel()
        let callback = onEnd; onEnd = nil; onMessage = nil; onReady = nil
        callback?()
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, !self.ended else { return }
                if let data { self.bytes.append(data) }
                guard self.bytes.count <= 8192 else { self.stop(); return }
                while self.bytes.count >= 4 {
                    let length = self.bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                    guard length > 0, length <= 2048 else { self.stop(); return }
                    guard self.bytes.count >= length + 4 else { break }
                    let payload = Data(self.bytes.dropFirst(4).prefix(length))
                    self.bytes.removeFirst(length + 4)
                    guard let message = try? JSONDecoder().decode(RelayInvitationMessage.self, from: payload) else {
                        self.stop(); return
                    }
                    self.onMessage?(message)
                    if self.ended { return }
                }
                if complete || error != nil { self.stop() } else { self.receive() }
            }
        }
    }
}

@MainActor public final class RelayReceiverInvitationServer {
    private let receiverID: UUID
    private let name: String
    private let keys: [UUID: Data]
    private let canAccept: (UUID) -> Bool
    private let accepted: (UUID) -> Void
    private var listener: NWListener?
    private var channels: [UUID: InvitationChannel] = [:]
    private var accepting = true
    public var onFailure: (() -> Void)?
    public var port: NWEndpoint.Port? {
        guard let listener, case .ready = listener.state else { return nil }
        return listener.port
    }
    public init(receiverID: UUID, name: String, keys: [UUID: Data],
                canAccept: @escaping (UUID) -> Bool, accepted: @escaping (UUID) -> Void) {
        self.receiverID = receiverID; self.name = name; self.keys = keys
        self.canAccept = canAccept; self.accepted = accepted
    }
    public func start(advertise: Bool = true) throws {
        guard listener == nil else { return }
        accepting = true
        let listener = try NWListener(using: RelayTLSParameters.invitationParameters(keys: keys))
        self.listener = listener
        if advertise {
            listener.service = NWListener.Service(name: "RelayReceiver-" + receiverID.uuidString,
                type: RelayReceiverDiscovery.serviceType,
                txtRecord: NWTXTRecord(["name": String(name.prefix(80)), "id": receiverID.uuidString, "v": "1"]))
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, self.listener === listener else { return }
                if case .failed = state { self.stop(); self.onFailure?() }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.admit(connection) ?? connection.cancel() }
        }
        listener.start(queue: .main)
    }
    public func stop() {
        accepting = false
        listener?.cancel(); listener = nil
        let old = channels.values; channels.removeAll()
        for channel in old { channel.stop() }
    }
    private func admit(_ connection: NWConnection) {
        guard accepting, channels.count < 4 else { connection.cancel(); return }
        let id = UUID(), challenge = UUID()
        let channel = InvitationChannel(connection)
        channels[id] = channel
        channel.onEnd = { [weak self] in self?.channels[id] = nil }
        channel.onReady = { [weak self, weak channel] in
            guard let self else { return }
            channel?.send(RelayInvitationMessage(kind: .challenge, receiverID: self.receiverID, challenge: challenge))
        }
        var consumed = false
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, !consumed, self.accepting,
                  message.isValidRequest(receiverID: self.receiverID, challenge: challenge, keys: self.keys),
                  let host = message.hostID, self.canAccept(host) else { channel?.stop(); return }
            consumed = true; self.accepting = false
            channel.send(RelayInvitationMessage(kind: .accepted, receiverID: self.receiverID,
                challenge: challenge, hostID: host)) { [weak self] sent in
                guard let self, self.listener != nil else { return }
                self.stop()
                if sent { self.accepted(host) } else { self.onFailure?() }
            }
        }
        channel.start()
    }
}

@MainActor public final class RelayReceiverInvitationClient {
    private var channel: InvitationChannel?
    private var completion: ((Bool) -> Void)?
    public init() {}
    public func connect(to endpoint: NWEndpoint, receiverID: UUID, hostID: UUID, key: Data,
                        completion: @escaping (Bool) -> Void) throws {
        cancel()
        let parameters = try RelayTLSParameters.invitationParameters(keys: [hostID: key])
        self.completion = completion
        let connection = NWConnection(to: endpoint, using: parameters)
        let channel = InvitationChannel(connection)
        self.channel = channel
        var challenge: UUID?
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, self.channel === channel,
                  message.version == 1, message.receiverID == receiverID else { self?.finish(false); return }
            switch message.kind {
            case .challenge:
                guard challenge == nil else { self.finish(false); return }
                challenge = message.challenge
                channel.send(RelayInvitationMessage(kind: .request, receiverID: receiverID,
                    challenge: message.challenge, hostID: hostID,
                    proof: RelayInvitationMessage.signature(receiverID: receiverID, challenge: message.challenge, hostID: hostID, key: key)))
            case .accepted:
                self.finish(message.challenge == challenge && message.hostID == hostID)
            case .request: self.finish(false)
            }
        }
        channel.onEnd = { [weak self, weak channel] in
            guard let self, self.channel === channel else { return }; self.finish(false)
        }
        channel.start()
    }
    public func cancel() { finish(false) }
    private func finish(_ accepted: Bool) {
        let callback = completion; completion = nil
        let channel = channel; self.channel = nil; channel?.stop()
        callback?(accepted)
    }
}
