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

    func connect(to host: String) {
        guard let port = NWEndpoint.Port(rawValue: 5001) else {
            print("Invalid port")
            return
        }

        connection?.cancel()
        streamDecoder = RelayStreamDecoder()
        nextControlSequence = 0
        pendingHelloRequestID = nil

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
                self.sendHello()
            case .failed(let error):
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
            completion: .contentProcessed { error in
                if let error {
                    print("Send error:", error)
                }
            }
        )
    }

    private func sendHello() {
        let hello = RelayControlMessage(
            kind: .hello,
            deviceName: "RelayIOS"
        )
        pendingHelloRequestID = hello.requestID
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
                self.processReceivedData(data)
            }

            if let error {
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
                print("Failed to decode Relay packet")
                continue
            }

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
            print("Received Relay pong:", message.requestID)
        }
    }
    private func handleDisconnect(_ connection: NWConnection) {
        guard self.connection === connection else { return }
        self.connection = nil
        self.streamDecoder = RelayStreamDecoder()
        self.nextControlSequence = 0
        self.pendingHelloRequestID = nil
    }

}
