import AVFoundation

final class MicrophoneAudioSource: RelayAudioSource {
    private let audioEngine = AVAudioEngine()
    private var preparedFormat: AVAudioFormat?
    private var ownsAudioSessionLease = false

    let displayName = "Microphone"

    var metricsContext: [String: String] {
        guard let preparedFormat else { return ["audioSource": "microphone"] }
        return [
            "audioSource": "microphone",
            "sourceSampleRateHz": String(preparedFormat.sampleRate),
            "sourceChannels": String(preparedFormat.channelCount),
            "sourceSampleFormat": String(describing: preparedFormat.commonFormat)
        ]
    }

    func prepare() throws -> AVAudioFormat {
        let session = AVAudioSession.sharedInstance()
        try RelayAudioSessionCoordinator.shared.acquireCapture()
        ownsAudioSessionLease = true

        do {
            try session.setPreferredIOBufferDuration(0.01)
            let format = audioEngine.inputNode.inputFormat(forBus: 0)
            preparedFormat = format
            print("Microphone format:", format)
            print("Audio session sample rate:", session.sampleRate)
            print("Audio session I/O buffer duration:", session.ioBufferDuration)
            return format
        } catch {
            RelayAudioSessionCoordinator.shared.releaseCapture()
            ownsAudioSessionLease = false
            throw error
        }
    }

    func start(
        onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        guard let preparedFormat else { throw RelayAudioSourceError.sourceNotPrepared }

        let inputNode = audioEngine.inputNode
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 441, format: preparedFormat) { buffer, _ in
            onBuffer(buffer)
        }

        audioEngine.prepare()
        try audioEngine.start()
        print("Microphone source started")
    }

    func stop() {
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        preparedFormat = nil
        if ownsAudioSessionLease {
            RelayAudioSessionCoordinator.shared.releaseCapture()
            ownsAudioSessionLease = false
        }
    }
}
