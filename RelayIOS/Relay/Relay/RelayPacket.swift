//
//  RelayPacket.swift
//  Relay
//
//  Created by Anas on 13/08/26.
//

import Foundation

struct RelayPacket {

    enum PacketType: UInt8 {
        case control = 1
        case audio = 2
    }

    let type: PacketType
    let sequence: UInt32
    let payload: Data
}
