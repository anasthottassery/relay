//
//  PCMFrameSplitter.swift
//  Relay
//
//  Created by Anas on 14/08/26.
//

import Foundation
import AVFoundation

struct PCMFrameSplitter {

    static func split(
        buffer: AVAudioPCMBuffer,
        frameSize: AVAudioFrameCount
    ) -> [Data] {

        guard buffer.format.channelCount == 1 else {
            print("Frame splitter currently supports mono only")
            return []
        }

        guard let samples = buffer.floatChannelData?[0] else {
            return []
        }

        let totalFrames = Int(buffer.frameLength)
        let size = Int(frameSize)

        var result: [Data] = []

        var offset = 0

        while offset + size <= totalFrames {

            let framePointer = samples + offset

            let byteCount =
                size * MemoryLayout<Float>.size

            let data = Data(
                bytes: framePointer,
                count: byteCount
            )

            result.append(data)

            offset += size
        }

        return result
    }
}
