import Foundation
import Network
import RelayCore

final class RelayTransport {

    private var listener: NWListener?
    private var connection: NWConnection?
    private var streamDecoder = RelayStreamDecoder()
    private var nextControlSequence: UInt32 = 0
    private let audioReceiver: AudioPacketReceiver

    init(audioPlayer: RelayAudioPlayer) {
        self.audioReceiver = AudioPacketReceiver(audioPlayer: audioPlayer)
    }

    func startServer() {
        do {
            let listener = try NWListener(using: .tcp, on: 5001)

            listener.stateUpdateHandler = { state in
                print("Listener state:", state)
            }

            listener.newConnectionHandler = { [weak self] newConnection in
                guard let self else { return }

                print("New connection received")

                // V1 intentionally supports one active peer. Reset decoder state when that
                // peer changes so partial bytes from an old TCP stream cannot leak into a new one.
                self.connection?.cancel()
                self.connection = newConnection
                self.streamDecoder = RelayStreamDecoder()
                self.nextControlSequence = 0

                newConnection.start(queue: .main)
                self.receiveData(from: newConnection)
            }

            listener.start(queue: .main)
            self.listener = listener
        } catch {
            print("Failed to start listener:", error)
        }
    }

    private func send(_ packet: RelayPacket, over connection: NWConnection) {
        let encodedPacket = RelayPacketCodec.encode(packet)
        guard encodedPacket.count <= RelayFramer.maximumFrameSize else {
            print("Encoded Relay packet exceeds maximum frame size")
            return
        }

        let framedData = RelayFramer.frame(encodedPacket)
        connection.send(content: framedData, completion: .contentProcessed { error in
            if let error {
                print("Send error:", error)
            }
        })
    }

    private func sendControlMessage(
        _ message: RelayControlMessage,
        over connection: NWConnection
    ) {
        do {
            let payload = try RelayControlCodec.encode(message)
            let packet = RelayPacket(
                type: .control,
                sequence: nextControlSequence,
                payload: payload
            )
            nextControlSequence &+= 1
            send(packet, over: connection)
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
                self.processReceivedData(data, from: connection)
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

    private func processReceivedData(_ data: Data, from connection: NWConnection) {
        // Keep framing behavior centralized in RelayCore instead of maintaining a second parser.
        for encodedPacket in streamDecoder.append(data) {
            guard let packet = RelayPacketCodec.decode(encodedPacket) else {
                print("Failed to decode Relay packet")
                continue
            }

            switch packet.type {
            case .audio:
                audioReceiver.receive(packet)
            case .control:
                handleControlPacket(packet, over: connection)
            }
        }
    }

    private func handleControlPacket(
        _ packet: RelayPacket,
        over connection: NWConnection
    ) {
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
            print("Hello Relay received from:", message.deviceName ?? "unknown peer")
            let acknowledgement = RelayControlMessage(
                kind: .helloAck,
                requestID: message.requestID,
                deviceName: "RelayMac"
            )
            sendControlMessage(acknowledgement, over: connection)

        case .helloAck:
            print("Received unexpected Hello Relay acknowledgement from peer")

        case .ping:
            let pong = RelayControlMessage(
                kind: .pong,
                requestID: message.requestID,
                deviceName: "RelayMac"
            )
            sendControlMessage(pong, over: connection)

        case .pong:
            print("Received Relay pong:", message.requestID)
        }
    }

    private func handleDisconnect(_ connection: NWConnection) {
        guard self.connection === connection else { return }
        self.connection = nil
        self.streamDecoder = RelayStreamDecoder()
        self.nextControlSequence = 0
    }
}
