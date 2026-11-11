import AVFoundation

/// Copies borrowed HAL memory into a preallocated slot. Does not retain the input.
nonisolated enum RelayCaptureBufferCopier {
    enum Result: Equatable { case copied, empty, formatMismatch, tooLarge }

    static func copy(_ input: UnsafePointer<AudioBufferList>, to slot: AVAudioPCMBuffer) -> Result {
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let bytesPerFrame = Int(slot.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0, let first = source.first else { return .formatMismatch }
        if source.allSatisfy({ $0.mDataByteSize == 0 }) { return .empty }
        let byteCount = Int(first.mDataByteSize)
        guard byteCount > 0, byteCount % bytesPerFrame == 0 else { return .formatMismatch }
        let frameCount = byteCount / bytesPerFrame
        guard frameCount <= Int(slot.frameCapacity) else { return .tooLarge }

        // Fetch the list AFTER setting frameLength. A previously fetched list can
        // still describe the previous length (zero on the first callback).
        slot.frameLength = AVAudioFrameCount(frameCount)
        let destination = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: slot.audioBufferList))
        guard source.count == destination.count else { return .formatMismatch }
        for index in source.indices {
            guard source[index].mNumberChannels == destination[index].mNumberChannels,
                  source[index].mDataByteSize == destination[index].mDataByteSize,
                  source[index].mData != nil, destination[index].mData != nil else { return .formatMismatch }
        }
        // Validate every channel before copying any channel. Only sample memory
        // is modified; the audioBufferList metadata is read-only.
        for index in source.indices {
            memcpy(destination[index].mData!, source[index].mData!, byteCount)
        }
        return .copied
    }
}
