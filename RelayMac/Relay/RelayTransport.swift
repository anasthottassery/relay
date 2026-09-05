import Foundation
import Network
import RelayCore

final class RelayTransport {

    private var listener: NWListener?
    private var connection: NWConnection?
    private var receiveBuffer = Data()
    private let audioReceiver: AudioPacketReceiver

    init(audioPlayer: RelayAudioPlayer) {
        self.audioReceiver =
            AudioPacketReceiver(audioPlayer: audioPlayer)
    }

    func startServer() {

        do {
            let listener = try NWListener(
                using: .tcp,
                on: 5001
            )

            listener.stateUpdateHandler = { state in
                print("Listener state:", state)
            }

            listener.newConnectionHandler = { [weak self] connection in

                print("New connection received")

                self?.connection = connection

                connection.start(queue: .main)

                self?.receiveData(from: connection)

            }

            listener.start(queue: .main)

            self.listener = listener

        } catch {
            print("Failed to start listener:", error)
        }
    }

    func send(_ message: String) {

        guard let connection else {
            print("No active connection")
            return
        }

        let data = Data(message.utf8)

        let framedData = RelayFramer.frame(data)

        connection.send(
            content: framedData,
            completion: .contentProcessed { error in

                if let error {
                    print("Send error:", error)
                } else {
                    print("Message sent:", message)
                }
            }
        )
    }

    private func receiveData(from connection: NWConnection) {

        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 1024
        ) { [weak self] data, _, isComplete, error in

            if let data {
                self?.processReceivedData(data)
            }

            if let error {
                print("Receive error:", error)
                return
            }

            if isComplete {
                print("Connection closed")
                return
            }

            self?.receiveData(from: connection)
        }
    }

    private func processReceivedData(_ data: Data) {

        receiveBuffer.append(data)

        while true {

            guard receiveBuffer.count >= 4 else {
                return
            }

            let lengthData = receiveBuffer.prefix(4)

            let length = lengthData.reduce(UInt32(0)) {
                result, byte in
                (result << 8) | UInt32(byte)
            }

            let messageLength = Int(length)

            guard receiveBuffer.count >= 4 + messageLength else {
                return
            }

            let start = receiveBuffer.index(
                receiveBuffer.startIndex,
                offsetBy: 4
            )

            let end = receiveBuffer.index(
                start,
                offsetBy: messageLength
            )

            let messageData = receiveBuffer[start..<end]

            let packetData = Data(messageData)

            if let packet = RelayPacketCodec.decode(packetData) {

                audioReceiver.receive(packet)

            } else {

                print("Failed to decode Relay packet")
            }

            if let message = String(
                data: messageData,
                encoding: .utf8
            ) {
                print("Relay message:", message)
            }

            receiveBuffer.removeSubrange(
                receiveBuffer.startIndex..<end
            )
        }
    }
}
