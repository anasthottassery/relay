//
//  AudioPacketReceiver.swift
//  Relay
//
//  Created by Anas on 15/08/26.
//

import Foundation
import RelayCore

final class AudioPacketReceiver {

    private let audioPlayer: RelayAudioPlayer

    init(audioPlayer: RelayAudioPlayer) {
        self.audioPlayer = audioPlayer
    }



    private var expectedSequence: UInt32 = 0

    private(set) var receivedPackets: UInt64 = 0
    private(set) var receivedBytes: UInt64 = 0
    private(set) var lostPackets: UInt64 = 0

    func receive(_ packet: RelayPacket) {

        guard packet.type == .audio else {
            return
        }

        if packet.sequence != expectedSequence {

            if packet.sequence > expectedSequence {
                let missing =
                    UInt64(packet.sequence - expectedSequence)

                lostPackets += missing
            }

            expectedSequence = packet.sequence + 1

        } else {

            expectedSequence += 1
        }

        receivedPackets += 1
        receivedBytes += UInt64(packet.payload.count)

        audioPlayer.play(packet.payload)

        if receivedPackets % 100 == 0 {
            printStatistics()
        }
    }

    func printStatistics() {

        print("---- Audio Statistics ----")
        print("Packets:", receivedPackets)
        print("Bytes:", receivedBytes)
        print("Lost:", lostPackets)
        print("--------------------------")
    }
}
