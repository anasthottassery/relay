import AVFoundation

protocol RelayAudioSource: AnyObject {
    var displayName: String { get }
    var metricsContext: [String: String] { get }

    func prepare() throws -> AVAudioFormat
    func start(
        onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) throws
    func stop()
}

enum RelayAudioSourceError: LocalizedError {
    case unsupportedFormat(sampleRate: Double, channels: AVAudioChannelCount, commonFormat: AVAudioCommonFormat)
    case sourceAlreadyRunning
    case sourceNotPrepared

    var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(sampleRate, channels, commonFormat):
            return "Relay currently accepts 48 kHz mono Float32 audio. Source is \(sampleRate) Hz, \(channels) channels, \(commonFormat)."
        case .sourceAlreadyRunning:
            return "Stop the current audio source before starting another one."
        case .sourceNotPrepared:
            return "Prepare the audio source before starting it."
        }
    }
}
