import AVFoundation
import RelayCore

final class GeneratedToneAudioSource: RelayAudioSource {
    private let sampleRate = 48_000.0
    private let frameCount = 480
    private let frequencyHz: Double
    private let durationFrames: UInt64
    private let queue = DispatchQueue(label: "relay.generated-tone-source", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Bool>()
    private var timer: DispatchSourceTimer?
    private var nextSample: UInt64 = 0
    private let format: AVAudioFormat

    let displayName = "Generated 440 Hz Tone"

    var metricsContext: [String: String] {
        [
            "audioSource": "generatedTone",
            "toneFrequencyHz": String(frequencyHz),
            "toneDurationSeconds": String(Double(durationFrames) / sampleRate),
            "sourceSampleRateHz": String(Int(sampleRate)),
            "sourceChannels": "1",
            "sourceSampleFormat": "Float32"
        ]
    }

    init(frequencyHz: Double = 440, durationSeconds: Double = 5) {
        self.frequencyHz = frequencyHz
        let requestedFrames = UInt64(max(1, durationSeconds * sampleRate))
        self.durationFrames = max(
            UInt64(frameCount),
            requestedFrames / UInt64(frameCount) * UInt64(frameCount)
        )
        self.format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!
        queue.setSpecific(key: queueKey, value: true)
    }

    func prepare() throws -> AVAudioFormat {
        nextSample = 0
        return format
    }

    func start(
        onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frameCount)
        ), let samples = buffer.floatChannelData?[0] else {
            throw RelayAudioSourceError.sourceNotPrepared
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalNanoseconds = Int(Double(frameCount) / sampleRate * 1_000_000_000)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(intervalNanoseconds))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let values = RelayTestSignal.monoSine(
                frequencyHz: self.frequencyHz,
                sampleRate: self.sampleRate,
                startingSample: self.nextSample,
                frameCount: self.frameCount,
                amplitude: 0.25
            )
            values.withUnsafeBufferPointer { source in
                guard let baseAddress = source.baseAddress else { return }
                samples.update(from: baseAddress, count: source.count)
            }
            buffer.frameLength = AVAudioFrameCount(self.frameCount)
            onBuffer(buffer)

            self.nextSample += UInt64(self.frameCount)
            if self.nextSample >= self.durationFrames {
                self.cleanUp()
                onCompletion(.success(()))
            }
        }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            cleanUp()
        } else {
            queue.sync { cleanUp() }
        }
    }

    private func cleanUp() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
    }
}
