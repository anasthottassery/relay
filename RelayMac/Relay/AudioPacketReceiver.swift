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
    private let metrics: RelayMetricsCollector

    init(audioPlayer: RelayAudioPlayer, metrics: RelayMetricsCollector) {
        self.audioPlayer = audioPlayer
        self.metrics = metrics
    }



    private var sequenceTracker = RelaySequenceTracker()

    private(set) var receivedPackets: UInt64 = 0
    private(set) var receivedBytes: UInt64 = 0
    private(set) var missingSequenceCount: UInt64 = 0

    func receive(_ packet: RelayPacket) {

        guard packet.type == .audio else {
            return
        }

        if let discontinuity = sequenceTracker.observe(packet.sequence) {
            metrics.recordSequenceDiscontinuity(
                missingCount: discontinuity.missingCount
            )
            missingSequenceCount &+= UInt64(discontinuity.missingCount)
        }

        receivedPackets += 1
        receivedBytes += UInt64(packet.payload.count)

        if let scheduledFrameCount = audioPlayer.play(packet.payload) {
            metrics.recordAudioBufferScheduled(frameCount: scheduledFrameCount)
        } else {
            metrics.recordAudioScheduleFailure()
        }

        if receivedPackets % 100 == 0 {
            printStatistics()
        }
    }

    func resetForNewSession() {
        sequenceTracker = RelaySequenceTracker()
        receivedPackets = 0
        receivedBytes = 0
        missingSequenceCount = 0
    }

    func printStatistics() {

        print("---- Audio Statistics ----")
        print("Packets:", receivedPackets)
        print("Bytes:", receivedBytes)
        print("Missing sequence values:", missingSequenceCount)
        print("--------------------------")
    }
}
