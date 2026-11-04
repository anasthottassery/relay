import Foundation
import RelayCore

final class RelayIOSAudioPacketReceiver {
    private let audioPlayer: RelayIOSAudioPlayer
    private let metrics: RelayMetricsCollector
    private var activeFormat: RelayAudioFormat?
    private var sequenceTracker = RelaySequenceTracker()

    init(audioPlayer: RelayIOSAudioPlayer, metrics: RelayMetricsCollector) {
        self.audioPlayer = audioPlayer
        self.metrics = metrics
    }

    func beginStream(
        format: RelayAudioFormat,
        bufferConfiguration: RelayPlaybackBufferConfiguration = .relayV1Default
    ) throws {
        activeFormat = nil
        try audioPlayer.start(format: format, bufferConfiguration: bufferConfiguration)
        activeFormat = format
        sequenceTracker = RelaySequenceTracker()
    }

    func receive(_ packet: RelayPacket) {
        guard packet.type == .audio else { return }
        guard let activeFormat,
              packet.payload.count > 0,
              packet.payload.count % activeFormat.bytesPerFrame == 0,
              packet.payload.count <= activeFormat.maximumPayloadBytes else {
            metrics.recordAudioScheduleFailure()
            print("Rejected iOS audio payload that does not match the incoming format")
            return
        }

        if let discontinuity = sequenceTracker.observe(packet.sequence) {
            metrics.recordSequenceDiscontinuity(missingCount: discontinuity.missingCount)
        }
        audioPlayer.enqueue(packet.payload)
    }

    func endStream() {
        audioPlayer.endStream()
        activeFormat = nil
    }

    func resetForNewSession() {
        audioPlayer.stop()
        activeFormat = nil
        sequenceTracker = RelaySequenceTracker()
    }
}
