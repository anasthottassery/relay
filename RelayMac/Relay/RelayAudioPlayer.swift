//
//  RelayAudioPlayer.swift
//  Relay
//
//  Created by Anas on 15/08/26.
//

import Foundation
import AVFoundation

final class RelayAudioPlayer {

    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()

    private let sampleRate: Double = 48_000
    private let channels: AVAudioChannelCount = 1

    func start() throws {

        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        )!

        audioEngine.attach(playerNode)

        audioEngine.connect(
            playerNode,
            to: audioEngine.mainMixerNode,
            format: format
        )

        try audioEngine.start()

        playerNode.play()

        print("Relay audio player started")
    }

    func play(_ data: Data) -> Int? {

        let bytesPerSample = MemoryLayout<Float>.size

        guard data.count % bytesPerSample == 0 else {
            print("Invalid PCM data size:", data.count)
            return nil
        }

        let frameCount = AVAudioFrameCount(
            data.count / bytesPerSample
        )

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: channels,
                interleaved: false
            )!,
            frameCapacity: frameCount
        ) else {
            return nil
        }

        buffer.frameLength = frameCount

        guard let destination =
            buffer.floatChannelData?[0]
        else {
            return nil
        }

        data.copyBytes(
            to: UnsafeMutableRawBufferPointer(
                start: destination,
                count: data.count
            )
        )

        playerNode.scheduleBuffer(buffer)
        return Int(frameCount)
    }

    func stop() {

        playerNode.stop()
        audioEngine.stop()

        print("Relay audio player stopped")
    }
}
