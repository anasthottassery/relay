//
//  PCMFrameizer.swift
//  Relay
//
//  Created by Anas on 14/08/26.
//

import Foundation
import AVFoundation
import RelayCore

final class PCMFrameizer {

    private let coreFrameizer: RelayPCMFrameizer

    init(frameSize: Int) {
        self.coreFrameizer = RelayPCMFrameizer(frameSize: frameSize)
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

        let sampleBuffer = UnsafeBufferPointer(
            start: samples,
            count: Int(buffer.frameLength)
        )
        return coreFrameizer.process(samples: sampleBuffer)
    }

    func reset() {
        coreFrameizer.reset()
    }

    func flush() -> Data? {
        coreFrameizer.flush()
    }
}
