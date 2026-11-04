import AVFoundation
import Foundation
import RelayCore

final class RelayAudioPlayer {
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var avAudioFormat: AVAudioFormat?
    private var wireFormat: RelayAudioFormat?

    func start(format: RelayAudioFormat) throws {
        guard format.isValidForRelayV1,
              let avFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(format.sampleRateHz),
                channels: AVAudioChannelCount(format.channelCount),
                interleaved: true
              ) else {
            throw RelayAudioPlaybackError.invalidFormat
        }

        stop()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: avFormat)

        do {
            try engine.start()
            player.play()
        } catch {
            engine.stop()
            throw error
        }

        self.audioEngine = engine
        self.playerNode = player
        self.avAudioFormat = avFormat
        self.wireFormat = format
        print("Relay audio player started:", format.description)
    }

    func play(_ data: Data) -> Int? {
        guard let playerNode,
              let avAudioFormat,
              let wireFormat,
              data.count > 0,
              data.count % wireFormat.bytesPerFrame == 0,
              data.count <= wireFormat.maximumPayloadBytes else {
            print("Audio payload does not match the negotiated PCM format")
            return nil
        }

        let frameCount = data.count / wireFormat.bytesPerFrame
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: avAudioFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard audioBuffers.count == 1,
              Int(audioBuffers[0].mNumberChannels) == Int(wireFormat.channelCount),
              let destination = audioBuffers[0].mData else {
            return nil
        }

        data.copyBytes(
            to: UnsafeMutableRawBufferPointer(start: destination, count: data.count)
        )
        playerNode.scheduleBuffer(buffer)
        return frameCount
    }

    func stop() {
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
        avAudioFormat = nil
        wireFormat = nil
    }
}

private enum RelayAudioPlaybackError: LocalizedError {
    case invalidFormat

    var errorDescription: String? {
        "RelayMac cannot create an audio player for the negotiated format."
    }
}
