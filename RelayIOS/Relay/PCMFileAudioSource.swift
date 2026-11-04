import AVFoundation
import Foundation

final class PCMFileAudioSource: RelayAudioSource {
    private let url: URL
    private let sourceID: String
    private let queue = DispatchQueue(label: "relay.audio-file-source")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let framesPerRead: AVAudioFrameCount = 480
    private var audioFile: AVAudioFile?
    private var timer: DispatchSourceTimer?
    private var ownsSecurityScope = false

    let displayName: String

    var metricsContext: [String: String] {
        guard let audioFile else { return ["audioSource": sourceID] }
        let format = audioFile.processingFormat
        return [
            "audioSource": sourceID,
            "sourceSampleRateHz": String(format.sampleRate),
            "sourceChannels": String(format.channelCount),
            "sourceSampleFormat": String(describing: format.commonFormat),
            "sourceFileExtension": url.pathExtension.lowercased(),
            "sourceAudioFrames": String(audioFile.length),
            "sourceDurationSeconds": String(Double(audioFile.length) / format.sampleRate)
        ]
    }

    init(
        url: URL,
        sourceID: String = "importedAudioFile",
        displayName: String = "Audio File"
    ) {
        self.url = url
        self.sourceID = sourceID
        self.displayName = displayName
        queue.setSpecific(key: queueKey, value: true)
    }

    func prepare() throws -> AVAudioFormat {
        ownsSecurityScope = url.startAccessingSecurityScopedResource()
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            releaseSecurityScope()
            throw error
        }
        guard let format = audioFile?.processingFormat else {
            audioFile = nil
            releaseSecurityScope()
            throw RelayAudioSourceError.sourceNotPrepared
        }
        return format
    }

    func start(
        onBuffer: @escaping (AVAudioPCMBuffer) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) throws {
        guard let audioFile else { throw RelayAudioSourceError.sourceNotPrepared }
        let format = audioFile.processingFormat
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: framesPerRead
        ) else {
            throw RelayAudioSourceError.sourceNotPrepared
        }

        let interval = Double(framesPerRead) / format.sampleRate
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now(),
            repeating: .nanoseconds(max(1, Int(interval * 1_000_000_000)))
        )
        timer.setEventHandler { [weak self] in
            guard let self, let activeFile = self.audioFile else { return }
            do {
                try activeFile.read(into: buffer, frameCount: self.framesPerRead)
                guard buffer.frameLength > 0 else {
                    self.complete(.success(()), callback: onCompletion)
                    return
                }

                onBuffer(buffer)
                if activeFile.framePosition >= activeFile.length {
                    self.complete(.success(()), callback: onCompletion)
                }
            } catch {
                self.complete(.failure(error), callback: onCompletion)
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

    private func complete(
        _ result: Result<Void, Error>,
        callback: @escaping (Result<Void, Error>) -> Void
    ) {
        cleanUp()
        callback(result)
    }

    private func cleanUp() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        audioFile = nil
        releaseSecurityScope()
    }

    private func releaseSecurityScope() {
        guard ownsSecurityScope else { return }
        url.stopAccessingSecurityScopedResource()
        ownsSecurityScope = false
    }
}
