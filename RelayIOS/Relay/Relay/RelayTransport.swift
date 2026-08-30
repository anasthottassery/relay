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
    private var receiveBuffer = Data()

    func connect(to host: String) {

        guard let port = NWEndpoint.Port(rawValue: 5001) else {
            print("Invalid port")
            return
        }

        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: port,
            using: .tcp
        )

        connection.stateUpdateHandler = { state in
            print("Connection state:", state)
        }

        connection.start(queue: .main)

        self.connection = connection

        receiveData(from: connection)

    }

    func send(_ data: Data) {

        guard let connection else {
            print("No active connection")
            return
        }

        let framedData = RelayFramer.frame(data)

        connection.send(
            content: framedData,
            completion: .contentProcessed { error in

                if let error {
                    print("Send error:", error)
                } else {
                    print("Data sent:", data.count, "bytes")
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
