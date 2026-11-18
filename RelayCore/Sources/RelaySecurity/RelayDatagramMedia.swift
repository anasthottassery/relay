import Foundation
import Network
import CryptoKit
import Darwin
import RelayCore

/// One fresh key per stream, sent only over the paired TLS control connection.
public enum RelayMediaKey {
    public static func generate() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

/// All socket state is confined to queue. No media socket callback runs on UI.
public final class RelayDatagramSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.media.send", qos: .userInitiated)
    private let handoff = DispatchSemaphore(value: 1)
    private let streamID: UUID
    private let key: Data
    private let metrics: RelayMetricsCollector
    private var listener: NWListener?
    private var connection: NWConnection?
    private var ready = false
    private var inFlight = 0
    private var stopped = false
    public init(streamID: UUID, key: Data, metrics: RelayMetricsCollector) {
        self.streamID = streamID; self.key = key; self.metrics = metrics
    }
    public func start(onPort: @escaping @Sendable (UInt16) -> Void,
                      onReady: @escaping @Sendable () -> Void,
                      onFailure: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            guard !stopped else { return }
            do {
                let listener = try NWListener(using: RelayDTLSParameters.make(preSharedKey: key))
                self.listener = listener
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.stopped else { return }
                    switch state {
                    case .ready: if let port = self.listener?.port { onPort(port.rawValue) }
                    case .failed(let error): onFailure(error.localizedDescription)
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    guard let self, !self.stopped, self.connection == nil else { connection.cancel(); return }
                    self.connection = connection
                    connection.stateUpdateHandler = { [weak self, weak connection] state in
                        guard let self, let connection, self.connection === connection, !self.stopped else { return }
                        switch state {
                        case .ready: self.ready = true; onReady()
                        case .failed(let error): onFailure(error.localizedDescription)
                        default: break
                        }
                    }
                    connection.start(queue: self.queue)
                }
                listener.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, !self.stopped, !self.ready else { return }
                    onFailure("The encrypted audio connection did not become ready. Reconnect your iPhone.")
                }
            } catch { onFailure(error.localizedDescription) }
        }
    }
    public func send(_ packets: [RelayPacket]) {
        guard handoff.wait(timeout: .now()) == .success else {
            metrics.recordMediaEvent(.senderDroppedPackets, count: UInt64(packets.count)); return
        }
        queue.async { [self] in
            defer { handoff.signal() }
            guard !stopped, ready, let connection else { return }
            for packet in packets {
                let datagrams = RelayMediaDatagram.encode(packet: packet, streamID: streamID)
                guard !datagrams.isEmpty, inFlight + datagrams.count <= 16 else {
                    metrics.recordMediaEvent(.senderDroppedPackets); continue
                }
                let completion = SendCompletion(remaining: datagrams.count)
                let bytes = datagrams.reduce(0) { $0 + $1.count }
                inFlight += datagrams.count
                for data in datagrams {
                    connection.send(content: data, completion: .contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        self.inFlight -= 1
                        completion.remaining -= 1
                        completion.failed = completion.failed || error != nil
                        if completion.remaining == 0 {
                            if completion.failed { self.metrics.recordSendFailure() }
                            else { self.metrics.recordSendCompleted(type: .audio, payloadBytes: packet.payload.count,
                                encodedPacketBytes: bytes, framedBytes: bytes) }
                        }
                    })
                }
            }
        }
    }
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            stopped = true; ready = false
            connection?.cancel(); connection = nil
            listener?.cancel(); listener = nil
        }
    }
    private final class SendCompletion: @unchecked Sendable {
        var remaining: Int; var failed = false
        init(remaining: Int) { self.remaining = remaining }
    }
}

public final class RelayDatagramReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.media.receive", qos: .userInitiated)
    private let connection: NWConnection
    private let metrics: RelayMetricsCollector
    private var reassembler: RelayMediaReassembler
    private var playout: RelayDeadlinePlayout
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var lastArrival: UInt64?
    private var lastIPArrival: UInt64?
    private var lastCallbackArrival: UInt64?
    private var expired: UInt64 = 0
    private var skipped: UInt64 = 0
    private var ready = false
    private var playoutEnabled = true
    public init(host: NWEndpoint.Host, port: UInt16, key: Data, streamID: UUID,
                format: RelayAudioFormat, metrics: RelayMetricsCollector) throws {
        guard format.isValidForRelayV1 else { throw MediaError.invalidFormat }
        guard let port = NWEndpoint.Port(rawValue: port) else { throw MediaError.invalidPort }
        connection = NWConnection(host: host, port: port, using: try RelayDTLSParameters.make(preSharedKey: key))
        self.metrics = metrics
        reassembler = RelayMediaReassembler(streamID: streamID, payloadBytes: format.maximumPayloadBytes)
        playout = RelayDeadlinePlayout(payloadBytes: format.maximumPayloadBytes)
    }
    public func start(onReady: @escaping @Sendable () -> Void,
                      onPacket: @escaping @Sendable (RelayPacket) -> Void,
                      onFailure: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            guard !stopped else { return }
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    self.ready = true
                    self.receive(onFailure: onFailure)
                    let timer = DispatchSource.makeTimerSource(queue: self.queue)
                    timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
                    timer.setEventHandler { [weak self] in self?.tick(onPacket: onPacket) }
                    self.timer = timer; timer.resume()
                    onReady()
                case .failed(let error): onFailure(error.localizedDescription)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, !self.stopped, !self.ready else { return }
                onFailure("The encrypted audio connection timed out. Reconnect to your Mac.")
            }
        }
    }
    private func receive(onFailure: @escaping @Sendable (String) -> Void) {
        connection.receiveMessage { [weak self] data, context, complete, error in
            guard let self, !self.stopped else { return }
            if let data, complete {
                // Network's IP timestamps use MONOTONIC_RAW, not DispatchTime's
                // uptime clock. Never subtract timestamps from different clocks.
                let rawNow = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
                if let last = self.lastCallbackArrival, rawNow >= last {
                    self.metrics.recordTiming(.mediaDatagramCallbackInterval, nanoseconds: rawNow - last)
                }
                self.lastCallbackArrival = rawNow
                if let ip = context?.protocolMetadata(definition: NWProtocolIP.definition) as? NWProtocolIP.Metadata,
                   ip.receiveTime > 0, rawNow >= ip.receiveTime {
                    let receivedAt = ip.receiveTime
                    self.metrics.recordMediaEvent(.timestampedDatagrams)
                    self.metrics.recordTiming(.mediaIPToCallback, nanoseconds: rawNow - receivedAt)
                    if let last = self.lastIPArrival, receivedAt >= last {
                        self.metrics.recordTiming(.mediaIPArrivalInterval, nanoseconds: receivedAt - last)
                    }
                    self.lastIPArrival = receivedAt
                } else { self.metrics.recordMediaEvent(.datagramsWithoutReceiveTimestamp) }
                self.metrics.recordMediaEvent(.datagramsReceived)
                self.metrics.recordTransportBytesReceived(data.count)
                let now = DispatchTime.now().uptimeNanoseconds
                if let fragment = RelayMediaDatagram.decode(data), fragment.streamID == self.reassembler.streamID,
                   fragment.totalBytes == self.reassembler.payloadBytes {
                    if let packet = self.reassembler.accept(fragment, now: now) {
                        self.metrics.recordPacketDecoded(type: .audio, payloadBytes: packet.payload.count)
                        if let last = self.lastArrival {
                            self.metrics.recordPlaybackArrivalInterval(nanoseconds: now - last, jitterEstimateNanoseconds: 0)
                            self.metrics.recordTiming(.mediaPacketArrivalInterval, nanoseconds: now - last)
                        }
                        self.lastArrival = now
                        if self.playoutEnabled {
                            switch self.playout.insert(packet, now: now) {
                            case .late: self.metrics.recordMediaEvent(.latePackets)
                            case .duplicate: self.metrics.recordMediaEvent(.duplicatePackets)
                            case .resynchronized: self.metrics.recordMediaEvent(.resynchronizations)
                            case .accepted: break
                            }
                        } else {
                            self.metrics.recordMediaEvent(.intentionallyPausedPackets)
                        }
                    }
                } else { self.metrics.recordMediaEvent(.invalidDatagrams) }
            }
            if let error { onFailure(error.localizedDescription) }
            else { self.receive(onFailure: onFailure) }
        }
    }
    private func tick(onPacket: @Sendable (RelayPacket) -> Void) {
        guard !stopped else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        reassembler.expire(now: now)
        if reassembler.expiredPackets > expired {
            metrics.recordMediaEvent(.expiredReassemblies, count: reassembler.expiredPackets - expired)
            expired = reassembler.expiredPackets
        }
        guard playoutEnabled else { return }
        for _ in 0..<4 {
            guard let output = playout.pop(now: now) else { break }
            if output.concealed { metrics.recordMediaEvent(.concealedPackets) }
            onPacket(output.packet)
        }
        if playout.skippedDeadlines > skipped {
            metrics.recordMediaEvent(.skippedDeadlines, count: playout.skippedDeadlines - skipped)
            skipped = playout.skippedDeadlines
        }
    }
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            stopped = true
            timer?.cancel(); timer = nil
            connection.cancel()
        }
    }
    /// Keep authenticated transport alive while discarding paused audio. Resume
    /// starts a fresh deadline timeline, never a backlog accumulated during a call.
    public func setPlayoutEnabled(_ enabled: Bool) {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            guard !stopped, playoutEnabled != enabled else { return }
            playoutEnabled = enabled
            reassembler = RelayMediaReassembler(streamID: reassembler.streamID, payloadBytes: reassembler.payloadBytes)
            playout = RelayDeadlinePlayout(payloadBytes: reassembler.payloadBytes)
            expired = 0; skipped = 0; lastArrival = nil
        }
    }
    private enum MediaError: Error { case invalidPort, invalidFormat }
}
