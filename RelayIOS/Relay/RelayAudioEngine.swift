import AVFoundation
import RelayCore

final class RelayAudioEngine {
    private let frameizer = PCMFrameizer(frameSize: 480)
    private var activeSource: RelayAudioSource?
    private var sequenceNumber: UInt32 = 0

    func start(
        source: RelayAudioSource,
        onPrepared: (AVAudioFormat, [String: String]) -> Void,
        onAudioPacket: @escaping (RelayPacket) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        guard activeSource == nil else {
            throw RelayAudioSourceError.sourceAlreadyRunning
        }

        let format: AVAudioFormat
        do {
            format = try source.prepare()
        } catch {
            source.stop()
            throw error
        }
        guard format.sampleRate == 48_000,
              format.channelCount == 1,
              format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved else {
            source.stop()
            throw RelayAudioSourceError.unsupportedFormat(
                sampleRate: format.sampleRate,
                channels: format.channelCount,
                commonFormat: format.commonFormat
            )
        }

        frameizer.reset()
        sequenceNumber = 0
        activeSource = source
        onPrepared(format, source.metricsContext)

        do {
            try source.start(
                onBuffer: { [weak self] buffer in
                    self?.process(buffer, onAudioPacket: onAudioPacket)
                },
                onCompletion: { [weak self] result in
                    guard let self else { return }
                    if case .success = result,
                       let finalPayload = self.frameizer.flush() {
                        let packet = RelayPacket(
                            type: .audio,
                            sequence: self.sequenceNumber,
                            payload: finalPayload
                        )
                        self.sequenceNumber &+= 1
                        onAudioPacket(packet)
                    } else if case .failure = result {
                        self.frameizer.reset()
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.activeSource = nil
                        self.frameizer.reset()
                        onCompletion(result)
                    }
                }
            )
        } catch {
            source.stop()
            activeSource = nil
            frameizer.reset()
            throw error
        }
    }

    func stop() {
        activeSource?.stop()
        activeSource = nil
        frameizer.reset()
    }

    private func process(
        _ buffer: AVAudioPCMBuffer,
        onAudioPacket: (RelayPacket) -> Void
    ) {
        for payload in frameizer.process(buffer: buffer) {
            let packet = RelayPacket(
                type: .audio,
                sequence: sequenceNumber,
                payload: payload
            )
            sequenceNumber &+= 1
            onAudioPacket(packet)
        }
    }
}
