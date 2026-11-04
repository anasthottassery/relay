import AVFoundation
import RelayCore

final class RelayAudioEngine {
    private var preparedSource: RelayPreparedAudioSource?
    private var activeSource: RelayPreparedAudioSource?
    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var wireFormat: RelayAudioFormat?
    private var frameizer: PCMFrameizer?
    private var sequenceNumber: UInt32 = 0
    private var isFinishing = false

    func prepare(source: RelayAudioSource) throws -> RelayPreparedAudioSource {
        guard preparedSource == nil, activeSource == nil else {
            throw RelayAudioSourceError.sourceAlreadyRunning
        }

        let format: AVAudioFormat
        do {
            format = try source.prepare()
        } catch {
            source.stop()
            throw error
        }

        let supportedPCMFormats: [AVAudioCommonFormat] = [
            .pcmFormatFloat32,
            .pcmFormatFloat64,
            .pcmFormatInt16,
            .pcmFormatInt32,
        ]
        guard format.sampleRate.isFinite,
              format.sampleRate > 0,
              format.channelCount == 1 || format.channelCount == 2,
              supportedPCMFormats.contains(format.commonFormat) else {
            source.stop()
            throw RelayAudioSourceError.unsupportedFormat(
                sampleRate: format.sampleRate,
                channels: format.channelCount,
                commonFormat: format.commonFormat
            )
        }

        let prepared = RelayPreparedAudioSource(source: source, sourceFormat: format)
        preparedSource = prepared
        return prepared
    }

    func cancelPreparation(_ prepared: RelayPreparedAudioSource) {
        guard preparedSource === prepared else { return }
        prepared.source.stop()
        preparedSource = nil
    }

    func start(
        preparedSource prepared: RelayPreparedAudioSource,
        using negotiatedFormat: RelayAudioFormat,
        onPrepared: (AVAudioFormat, RelayAudioFormat, [String: String]) -> Void,
        onAudioPacket: @escaping (RelayPacket) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        guard preparedSource === prepared else {
            throw RelayAudioSourceError.sourceNotPrepared
        }
        guard negotiatedFormat.isValidForRelayV1,
              UInt16(prepared.sourceFormat.channelCount) == negotiatedFormat.channelCount else {
            cancelPreparation(prepared)
            throw RelayAudioSourceError.noCompatiblePeerFormat
        }

        guard let output = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(negotiatedFormat.sampleRateHz),
            channels: AVAudioChannelCount(negotiatedFormat.channelCount),
            interleaved: true
        ), let converter = AVAudioConverter(from: prepared.sourceFormat, to: output) else {
            cancelPreparation(prepared)
            throw RelayAudioSourceError.conversionFailed("AVAudioConverter could not be created")
        }

        self.preparedSource = nil
        self.activeSource = prepared
        self.converter = converter
        self.outputFormat = output
        self.wireFormat = negotiatedFormat
        self.frameizer = PCMFrameizer(format: output, wireFormat: negotiatedFormat)
        self.sequenceNumber = 0
        self.isFinishing = false
        onPrepared(prepared.sourceFormat, negotiatedFormat, prepared.metricsContext)

        do {
            try prepared.source.start(
                onBuffer: { [weak self] buffer in
                    guard let self, !self.isFinishing else { return }
                    if let error = self.convertAndEmit(buffer, onAudioPacket: onAudioPacket) {
                        self.completeSource(
                            .failure(error),
                            prepared: prepared,
                            onAudioPacket: onAudioPacket,
                            onCompletion: onCompletion
                        )
                    }
                },
                onCompletion: { [weak self] result in
                    self?.completeSource(
                        result,
                        prepared: prepared,
                        onAudioPacket: onAudioPacket,
                        onCompletion: onCompletion
                    )
                }
            )
        } catch {
            prepared.source.stop()
            clearActiveSource()
            throw error
        }
    }

    func stop() {
        isFinishing = true
        preparedSource?.source.stop()
        preparedSource = nil
        activeSource?.source.stop()
        clearActiveSource()
    }

    private func convertAndEmit(
        _ input: AVAudioPCMBuffer,
        onAudioPacket: (RelayPacket) -> Void
    ) -> Error? {
        guard let converter, let outputFormat, let wireFormat, let frameizer else {
            return RelayAudioSourceError.sourceNotPrepared
        }

        let rateRatio = outputFormat.sampleRate / input.format.sampleRate
        let estimatedFrames = ceil(Double(input.frameLength) * rateRatio) + 128
        guard estimatedFrames <= Double(UInt32.max),
              let output = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(max(1, Int(estimatedFrames)))
              ) else {
            return RelayAudioSourceError.conversionFailed("Output buffer allocation failed")
        }

        var inputProvided = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            guard !inputProvided else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputProvided = true
            inputStatus.pointee = .haveData
            return input
        }

        if status == .error {
            return RelayAudioSourceError.conversionFailed(
                conversionError?.localizedDescription ?? "Unknown conversion error"
            )
        }
        guard output.frameLength > 0 else { return nil }
        guard let payloads = frameizer.process(buffer: output) else {
            return RelayAudioSourceError.conversionFailed("Converted buffer did not match \(wireFormat.identifier)")
        }
        emit(payloads, onAudioPacket: onAudioPacket)
        return nil
    }

    private func completeSource(
        _ result: Result<Void, Error>,
        prepared: RelayPreparedAudioSource,
        onAudioPacket: @escaping (RelayPacket) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard activeSource === prepared, !isFinishing else { return }
        isFinishing = true

        var finalResult = result
        if case .success = result {
            do {
                try drainConverter(onAudioPacket: onAudioPacket)
                if let finalPayload = frameizer?.flush() {
                    emit([finalPayload], onAudioPacket: onAudioPacket)
                }
            } catch {
                finalResult = .failure(error)
            }
        } else {
            frameizer?.reset()
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSource === prepared else { return }
            prepared.source.stop()
            self.clearActiveSource()
            onCompletion(finalResult)
        }
    }

    private func drainConverter(onAudioPacket: (RelayPacket) -> Void) throws {
        guard let converter, let outputFormat, let wireFormat, let frameizer else { return }

        for _ in 0..<8 {
            let capacity = AVAudioFrameCount(max(2_048, Int(wireFormat.framesPerPacket) * 4))
            guard let output = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: capacity
            ) else {
                throw RelayAudioSourceError.conversionFailed("Could not allocate final conversion buffer")
            }

            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            if status == .error {
                throw RelayAudioSourceError.conversionFailed(
                    conversionError?.localizedDescription ?? "Final conversion failed"
                )
            }
            if output.frameLength > 0 {
                guard let payloads = frameizer.process(buffer: output) else {
                    throw RelayAudioSourceError.conversionFailed("Final converted buffer was invalid")
                }
                emit(payloads, onAudioPacket: onAudioPacket)
            }
            if status == .endOfStream || output.frameLength == 0 { return }
        }
        throw RelayAudioSourceError.conversionFailed("Converter did not finish draining its final samples")
    }

    private func emit(_ payloads: [Data], onAudioPacket: (RelayPacket) -> Void) {
        for payload in payloads {
            let packet = RelayPacket(
                type: .audio,
                sequence: sequenceNumber,
                payload: payload
            )
            sequenceNumber &+= 1
            onAudioPacket(packet)
        }
    }

    private func clearActiveSource() {
        activeSource = nil
        converter = nil
        outputFormat = nil
        wireFormat = nil
        frameizer?.reset()
        frameizer = nil
        sequenceNumber = 0
        isFinishing = false
    }
}
