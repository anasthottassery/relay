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
    private var activeFormat: RelayAudioFormat?

    init(audioPlayer: RelayAudioPlayer, metrics: RelayMetricsCollector) {
        self.audioPlayer = audioPlayer
        self.metrics = metrics
    }



    private var sequenceTracker = RelaySequenceTracker()

    private(set) var receivedPackets: UInt64 = 0
    private(set) var receivedBytes: UInt64 = 0
    private(set) var missingSequenceCount: UInt64 = 0

    func beginStream(
        format: RelayAudioFormat,
        bufferConfiguration: RelayPlaybackBufferConfiguration
    ) throws {
        activeFormat = nil
        try audioPlayer.start(format: format, bufferConfiguration: bufferConfiguration)
        activeFormat = format
        sequenceTracker = RelaySequenceTracker()
        receivedPackets = 0
        receivedBytes = 0
        missingSequenceCount = 0
    }

    func endStream() {
        audioPlayer.endStream()
        activeFormat = nil
    }

    func receive(_ packet: RelayPacket) {

        guard packet.type == .audio else {
            return
        }

        guard let activeFormat,
              packet.payload.count > 0,
              packet.payload.count % activeFormat.bytesPerFrame == 0,
              packet.payload.count <= activeFormat.maximumPayloadBytes else {
            metrics.recordAudioScheduleFailure()
            print("Rejected audio packet that does not match the active stream format")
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

        audioPlayer.enqueue(packet.payload)

        if receivedPackets % 100 == 0 {
            printStatistics()
        }
    }

    func resetForNewSession() {
        audioPlayer.stop()
        activeFormat = nil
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
