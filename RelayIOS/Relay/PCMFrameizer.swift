import AVFoundation
import RelayCore

/// AVFoundation adapter that validates converted buffers before shared packet framing.
final class PCMFrameizer {
    private let format: AVAudioFormat
    private let coreFrameizer: RelayPCMFrameizer

    init(format: AVAudioFormat, wireFormat: RelayAudioFormat) {
        self.format = format
        self.coreFrameizer = RelayPCMFrameizer(
            framesPerPacket: Int(wireFormat.framesPerPacket),
            channelCount: Int(wireFormat.channelCount)
        )
    }

    func process(buffer: AVAudioPCMBuffer) -> [Data]? {
        guard buffer.format.isEqual(format),
              format.commonFormat == .pcmFormatFloat32,
              format.isInterleaved,
              let audioBuffer = UnsafeMutableAudioBufferListPointer(
                buffer.mutableAudioBufferList
              ).first,
              Int(audioBuffer.mNumberChannels) == Int(format.channelCount),
              let data = audioBuffer.mData else {
            return nil
        }

        let sampleCount = Int(buffer.frameLength) * Int(format.channelCount)
        let requiredBytes = sampleCount * MemoryLayout<Float>.size
        guard Int(audioBuffer.mDataByteSize) >= requiredBytes else { return nil }

        let samples = UnsafeBufferPointer(
            start: data.assumingMemoryBound(to: Float.self),
            count: sampleCount
        )
        return coreFrameizer.process(interleavedSamples: samples)
    }

    func flush() -> Data? {
        coreFrameizer.flush()
    }

    func reset() {
        coreFrameizer.reset()
    }
}
