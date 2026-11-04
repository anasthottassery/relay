//
//  RelayTransport.swift
//  Relay
//
//  Created by Anas on 12/08/26.
//

import Foundation
import Network
import RelayCore

final class RelayTransport {

    private var connection: NWConnection?
    private var streamDecoder = RelayStreamDecoder()
    private var nextControlSequence: UInt32 = 0
    private var pendingHelloRequestID: UUID?
    private var activeSessionID: UUID?
    private let metrics = RelayMetricsCollector(endpoint: .iosSender)
    private var metricsRunActive = false
    private var metricsContext: [String: String] = [:]
    private var pingTimer: DispatchSourceTimer?
    private var pendingPings: [UUID: UInt64] = [:]

    func connect(to host: String) {
        guard let port = NWEndpoint.Port(rawValue: 5001) else {
            print("Invalid port")
            return
        }

        finishMetricsRun()
        connection?.cancel()
        streamDecoder = RelayStreamDecoder()
        nextControlSequence = 0
        pendingHelloRequestID = nil
        activeSessionID = nil
        pendingPings.removeAll()
        metricsContext = [:]

        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: port,
            using: .tcp
        )

        self.connection = connection

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else {
                return
            }

            print("Connection state:", state)

            switch state {
            case .ready:
                self.metrics.beginRun()
                self.metricsRunActive = true
                self.sendHello()
                self.startPingTimer(for: connection)
            case .failed(let error):
                if !self.metricsRunActive {
                    self.metrics.beginRun()
                    self.metricsRunActive = true
                }
                self.metrics.recordConnectionFailure()
                print("Connection failed:", error)
                self.handleDisconnect(connection)
            case .cancelled:
                self.handleDisconnect(connection)
            default:
                break
            }
        }

        connection.start(queue: .main)
        receiveData(from: connection)
    }

    /// Encodes a typed Relay packet, adds the TCP stream frame, and sends it.
    func send(_ packet: RelayPacket) {
        guard let connection else {
            print("No active connection")
            return
        }

        let encodedPacket = RelayPacketCodec.encode(packet)
        guard encodedPacket.count <= RelayFramer.maximumFrameSize else {
            print("Encoded Relay packet exceeds maximum frame size")
            return
        }

        let framedData = RelayFramer.frame(encodedPacket)
        connection.send(
            content: framedData,
            completion: .contentProcessed { [weak self] error in
                if let error {
                    self?.metrics.recordSendFailure()
                    print("Send error:", error)
                } else {
                    self?.metrics.recordSendCompleted(
                        type: packet.type,
                        payloadBytes: packet.payload.count,
                        encodedPacketBytes: encodedPacket.count,
                        framedBytes: framedData.count
                    )
                }
            }
        )
    }

    @discardableResult
    func exportMetricsReport() -> URL? {
        guard metricsRunActive else { return nil }
        return writeMetricsReport()
    }

    func setMetricsContext(_ context: [String: String]) {
        metricsContext = context
    }

    func currentMetricsSnapshot() -> RelayMetricsSnapshot {
        metrics.snapshot()
    }

    private func sendHello() {
        let hello = RelayControlMessage(
            kind: .hello,
            deviceName: "RelayIOS"
        )
        pendingHelloRequestID = hello.requestID
        activeSessionID = hello.requestID
        sendControlMessage(hello)
    }

    private func sendControlMessage(_ message: RelayControlMessage) {
        do {
            let payload = try RelayControlCodec.encode(message)
            let packet = RelayPacket(
                type: .control,
                sequence: nextControlSequence,
                payload: payload
            )
            nextControlSequence &+= 1
            send(packet)
        } catch {
            print("Failed to encode control message:", error)
        }
    }

    private func receiveData(from connection: NWConnection) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 64 * 1024
        ) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.connection === connection else {
                return
            }

            if let data, !data.isEmpty {
                self.metrics.recordTransportBytesReceived(data.count)
                self.processReceivedData(data)
            }

            if let error {
                self.metrics.recordReceiveFailure()
                print("Receive error:", error)
                self.handleDisconnect(connection)
                return
            }

            if isComplete {
                print("Connection closed")
                self.handleDisconnect(connection)
                return
            }

            self.receiveData(from: connection)
        }
    }

    private func processReceivedData(_ data: Data) {
        // TCP reads are arbitrary byte chunks. RelayStreamDecoder owns all outer-frame parsing.
        for encodedPacket in streamDecoder.append(data) {
            guard let packet = RelayPacketCodec.decode(encodedPacket) else {
                metrics.recordPacketDecodeFailure()
                print("Failed to decode Relay packet")
                continue
            }

            metrics.recordPacketDecoded(type: packet.type, payloadBytes: packet.payload.count)

            switch packet.type {
            case .control:
                handleControlPacket(packet)
            case .audio:
                // iOS receive-side audio playback is a later milestone. The typed packet is
                // recognized here so it is never accidentally interpreted as UTF-8 control text.
                print("Received audio packet on iOS; receive-side playback is not implemented yet")
            }
        }
    }

    private func handleControlPacket(_ packet: RelayPacket) {
        let message: RelayControlMessage
        do {
            message = try RelayControlCodec.decode(packet.payload)
        } catch {
            metrics.recordControlDecodeFailure()
            print("Failed to decode Relay control message:", error)
            return
        }

        guard message.protocolVersion == RelayControlMessage.currentProtocolVersion else {
            print("Unsupported Relay control protocol version:", message.protocolVersion)
            return
        }

        switch message.kind {
        case .hello:
            print("Received Hello Relay from:", message.deviceName ?? "unknown peer")
            sendControlMessage(
                RelayControlMessage(
                    kind: .helloAck,
                    requestID: message.requestID,
                    deviceName: "RelayIOS"
                )
            )

        case .helloAck:
            guard message.requestID == pendingHelloRequestID else {
                print("Ignoring unmatched Hello Relay acknowledgement")
                return
            }
            pendingHelloRequestID = nil
            print("Hello Relay acknowledged by:", message.deviceName ?? "peer")

        case .ping:
            sendControlMessage(
                RelayControlMessage(
                    kind: .pong,
                    requestID: message.requestID,
                    deviceName: "RelayIOS"
                )
            )

        case .pong:
            guard let startedAt = pendingPings.removeValue(forKey: message.requestID) else {
                print("Ignoring unmatched Relay pong:", message.requestID)
                return
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= startedAt {
                metrics.recordRoundTripTime(nanoseconds: now - startedAt)
            }
        }
    }

    private func startPingTimer(for connection: NWConnection) {
        stopPingTimer()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection else { return }
            self.sendPing()
        }
        pingTimer = timer
        timer.resume()
    }

    private func sendPing() {
        let now = DispatchTime.now().uptimeNanoseconds
        let timeout: UInt64 = 5_000_000_000
        let expired = pendingPings.compactMap { id, startedAt in
            now >= startedAt && now - startedAt >= timeout ? id : nil
        }
        for id in expired {
            pendingPings.removeValue(forKey: id)
            metrics.recordRoundTripTimeout()
        }

        guard pendingPings.count < 4 else { return }
        let ping = RelayControlMessage(kind: .ping, deviceName: "RelayIOS")
        pendingPings[ping.requestID] = now
        sendControlMessage(ping)
    }

    private func stopPingTimer() {
        pingTimer?.setEventHandler {}
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func finishMetricsRun() {
        stopPingTimer()
        pendingPings.removeAll()
        guard metricsRunActive else { return }
        metricsRunActive = false

        _ = writeMetricsReport()
    }

    private func writeMetricsReport() -> URL? {
        var context = [
            "transport": "Network.framework TCP",
            "endpoint": "iOS sender",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "appBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "audioFormat": "48 kHz mono Float32, 480 samples per audio packet (10 ms)"
        ]
        if let activeSessionID {
            context["peerSessionID"] = activeSessionID.uuidString
        }
        context.merge(metricsContext) { _, newValue in newValue }
        let report = metrics.makeReport(context: context)
        let snapshot = report.snapshot
        let filename = "relay-metrics-ios-\(snapshot.runID.uuidString).json"
        guard let directory = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else {
            print("Could not locate Documents directory for metrics report")
            return nil
        }

        let uniqueFilename = filename.replacingOccurrences(
            of: ".json",
            with: "-\(UUID().uuidString).json"
        )
        let url = directory.appendingPathComponent(uniqueFilename)
        do {
            try report.writeJSON(to: url)
            print("Saved Relay metrics report:", url.path)
            return url
        } catch {
            print("Could not save Relay metrics report:", error)
            return nil
        }
    }

    private func handleDisconnect(_ connection: NWConnection) {
        guard self.connection === connection else { return }
        finishMetricsRun()
        self.connection = nil
        self.streamDecoder = RelayStreamDecoder()
        self.nextControlSequence = 0
        self.pendingHelloRequestID = nil
        self.activeSessionID = nil
    }

}
