import AVFoundation

/// A source opened for format inspection but not yet producing audio.
final class RelayPreparedAudioSource {
    let source: RelayAudioSource
    let sourceFormat: AVAudioFormat
    let metricsContext: [String: String]
    let displayName: String

    init(source: RelayAudioSource, sourceFormat: AVAudioFormat) {
        self.source = source
        self.sourceFormat = sourceFormat
        self.metricsContext = source.metricsContext
        self.displayName = source.displayName
    }
}
