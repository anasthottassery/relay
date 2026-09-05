//
//  PCMDataConverter.swift
//  Relay
//
//  Created by Anas on 13/08/26.
//

import Foundation
import AVFoundation

struct PCMDataConverter {

    static func data(from buffer: AVAudioPCMBuffer) -> Data? {

        guard buffer.format.channelCount > 0 else {
            return nil
        }

        guard let channelData = buffer.floatChannelData?[0] else {
            return nil
        }

        let frameCount = Int(buffer.frameLength)

        let byteCount = frameCount * MemoryLayout<Float>.size

        return Data(
            bytes: channelData,
            count: byteCount
        )

    }
}
