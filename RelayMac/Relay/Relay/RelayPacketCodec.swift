//
//  RelayPacketCodec.swift
//  Relay
//
//  Created by Anas on 13/08/26.
//

import Foundation

struct RelayPacketCodec {

    static func encode(_ packet: RelayPacket) -> Data {

        var data = Data()

        var version: UInt8 = 1
        var type = packet.type.rawValue
        var sequence = packet.sequence.bigEndian
        var length = UInt32(packet.payload.count).bigEndian

        data.append(&version, count: 1)
        data.append(&type, count: 1)
        data.append(contentsOf: withUnsafeBytes(of: sequence) { Data($0) })
        data.append(contentsOf: withUnsafeBytes(of: length) { Data($0) })

        data.append(packet.payload)

        return data
    }

    static func decode(_ data: Data) -> RelayPacket? {

        // Header:
        // 1 byte  version
        // 1 byte  type
        // 4 bytes sequence
        // 4 bytes payload length
        //
        // Total = 10 bytes

        guard data.count >= 10 else {
            return nil
        }

        let version = data[data.startIndex]

        guard version == 1 else {
            return nil
        }

        let typeValue = data[data.startIndex + 1]

        guard let type = RelayPacket.PacketType(
            rawValue: typeValue
        ) else {
            return nil
        }

        // -------------------------
        // Sequence
        // -------------------------

        let sequenceStart = data.startIndex + 2
        let sequenceEnd = sequenceStart + 4

        let sequenceData = data[sequenceStart..<sequenceEnd]

        let sequence = sequenceData.reduce(UInt32(0)) {
            result, byte in
            (result << 8) | UInt32(byte)
        }

        // -------------------------
        // Payload length
        // -------------------------

        let lengthStart = sequenceEnd
        let lengthEnd = lengthStart + 4

        let lengthData = data[lengthStart..<lengthEnd]

        let payloadLength = lengthData.reduce(UInt32(0)) {
            result, byte in
            (result << 8) | UInt32(byte)
        }

        // -------------------------
        // Payload
        // -------------------------

        let payloadStart = lengthEnd
        let payloadEnd = payloadStart + Int(payloadLength)

        guard data.count >= payloadEnd else {
            return nil
        }

        let payload = Data(
            data[payloadStart..<payloadEnd]
        )

        return RelayPacket(
            type: type,
            sequence: sequence,
            payload: payload
        )
    }
}
