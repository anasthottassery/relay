import AVFoundation
import Foundation
import RelayCore

/// Streams one bundled P4 WAV fixture at its playback rate after converting it to
/// the format accepted by the iPhone. The source queue serializes reads and stop.
final class RelayMacTestFileSource {
    private let queue = DispatchQueue(label: "relay.mac.test-file-source")
    private let wireFormat: RelayAudioFormat
    private var audioFile: AVAudioFile?
    private var inputBuffer: AVAudioPCMBuffer?
    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var timer: DispatchSourceTimer?
    private var nextSequence: UInt32 = 0
    private var onPacket: ((RelayPacket) -> Void)?
    private var onCompletion: ((Result<Void, Error>) -> Void)?

    init(url: URL, wireFormat: RelayAudioFormat) throws {
        guard wireFormat.isValidForRelayV1 else {
            throw RelayMacTestFileError.invalidWireFormat
        }
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        guard UInt16(sourceFormat.channelCount) == wireFormat.channelCount,
              sourceFormat.sampleRate > 0,
              let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(wireFormat.sampleRateHz),
                channels: AVAudioChannelCount(wireFormat.channelCount),
                interleaved: true
              ),
              let converter = AVAudioConverter(from: sourceFormat, to: outputFormat),
              let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(wireFormat.framesPerPacket)
              ) else {
            throw RelayMacTestFileError.incompatibleFixture
        }

        self.wireFormat = wireFormat
        audioFile = file
        self.inputBuffer = inputBuffer
        self.converter = converter
        self.outputFormat = outputFormat
    }

    func start(
        onPacket: @escaping (RelayPacket) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) {
        queue.sync {
            self.onPacket = onPacket
            self.onCompletion = onCompletion
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let interval = Double(wireFormat.framesPerPacket) / Double(wireFormat.sampleRateHz)
            let intervalNanoseconds = max(1, Int(interval * 1_000_000_000))
            timer.schedule(
                deadline: .now(),
                repeating: .nanoseconds(intervalNanoseconds),
                leeway: .milliseconds(1)
            )
            timer.setEventHandler { [weak self] in
                self?.readAndEmitNextPacket()
            }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.sync {
            cleanUp()
        }
    }

    private func readAndEmitNextPacket() {
        guard let audioFile, let inputBuffer, let converter, let outputFormat else {
            finish(.failure(RelayMacTestFileError.sourceUnavailable))
            return
        }

        do {
            try audioFile.read(
                into: inputBuffer,
                frameCount: AVAudioFrameCount(wireFormat.framesPerPacket)
            )
        } catch {
            finish(.failure(error))
            return
        }

        guard inputBuffer.frameLength > 0 else {
            finish(.success(()))
            return
        }

        let rateRatio = outputFormat.sampleRate / inputBuffer.format.sampleRate
        let estimatedFrames = ceil(Double(inputBuffer.frameLength) * rateRatio) + 128
        guard estimatedFrames <= Double(UInt32.max),
              let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(max(1, Int(estimatedFrames)))
              ) else {
            finish(.failure(RelayMacTestFileError.conversionFailed))
            return
        }

        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            guard !suppliedInput else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }
        guard status != .error,
              outputBuffer.frameLength > 0,
              let payload = makePayload(from: outputBuffer) else {
            finish(.failure(
                conversionError ?? RelayMacTestFileError.conversionFailed as NSError
            ))
            return
        }

        onPacket?(RelayPacket(type: .audio, sequence: nextSequence, payload: payload))
        nextSequence &+= 1
        if audioFile.framePosition >= audioFile.length {
            finish(.success(()))
        }
    }

    private func makePayload(from buffer: AVAudioPCMBuffer) -> Data? {
        let byteCount = Int(buffer.frameLength) * wireFormat.bytesPerFrame
        let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard byteCount > 0,
              byteCount <= wireFormat.maximumPayloadBytes,
              audioBuffers.count == 1,
              Int(audioBuffers[0].mNumberChannels) == Int(wireFormat.channelCount),
              let source = audioBuffers[0].mData else { return nil }
        return Data(bytes: source, count: byteCount)
    }

    private func finish(_ result: Result<Void, Error>) {
        let completion = onCompletion
        cleanUp()
        completion?(result)
    }

    private func cleanUp() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        audioFile = nil
        inputBuffer = nil
        converter = nil
        outputFormat = nil
        onPacket = nil
        onCompletion = nil
    }
}

private enum RelayMacTestFileError: LocalizedError {
    case invalidWireFormat
    case incompatibleFixture
    case conversionFailed
    case sourceUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidWireFormat:
            "The Mac test fixture requires a valid Relay V1 format."
        case .incompatibleFixture:
            "The bundled WAV fixture does not match the negotiated channel count."
        case .conversionFailed:
            "RelayMac could not convert the bundled fixture to the negotiated PCM format."
        case .sourceUnavailable:
            "The bundled Mac audio fixture is no longer available."
        }
    }
}
