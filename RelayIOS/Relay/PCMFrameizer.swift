//
//  PCMFrameizer.swift
//  Relay
//
//  Created by Anas on 14/08/26.
//

import Foundation
import AVFoundation

final class PCMFrameizer {

    private let frameSize: Int

    private var pendingSamples = [Float]()

    init(frameSize: Int) {
        self.frameSize = frameSize
    }

    func process(
        buffer: AVAudioPCMBuffer
    ) -> [Data] {

        guard buffer.format.channelCount == 1 else {
            return []
        }

        guard let samples =
            buffer.floatChannelData?[0]
        else {
            return []
        }

        let incomingFrameCount =
            Int(buffer.frameLength)

        // Add incoming samples to our pending buffer.
        for index in 0..<incomingFrameCount {
            pendingSamples.append(samples[index])
        }

        var outputFrames: [Data] = []

        while pendingSamples.count >= frameSize {

            let frameSamples = Array(
                pendingSamples.prefix(frameSize)
            )

            let frameData = frameSamples.withUnsafeBytes {
                Data($0)
            }

            outputFrames.append(frameData)

            pendingSamples.removeFirst(frameSize)
        }

        return outputFrames
    }
}
