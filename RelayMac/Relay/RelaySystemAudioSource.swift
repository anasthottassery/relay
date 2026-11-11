import AVFoundation
import ScreenCaptureKit
import RelayCore

/// ScreenCaptureKit delivers on a private serial queue. Only packet batches cross
/// to the transport's main queue; at most one batch is waiting there at a time.
nonisolated final class RelaySystemAudioSource: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.mac.system-audio", qos: .userInitiated)
    private let handoff = DispatchSemaphore(value: 1)
    private let lock = NSLock()
    private var stopped = false
    @MainActor private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000, channels: 2, interleaved: true)!
    private let frameizer = RelayPCMFrameizer(framesPerPacket: 480, channelCount: 2)
    private var sequence: UInt32 = 0
    private let onPackets: @MainActor @Sendable ([RelayPacket]) -> Void
    private let onFailure: @MainActor @Sendable (String) -> Void

    init(onPackets: @escaping @MainActor @Sendable ([RelayPacket]) -> Void,
         onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        self.onPackets = onPackets
        self.onFailure = onFailure
    }

    @MainActor func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        guard !isStopped else { throw CancellationError() }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
        if isStopped { try? await stream.stopCapture(); throw CancellationError() }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        // start() also checks cancellation after its permission/start awaits.
        Task { @MainActor in if let stream { try? await stream.stopCapture() } }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail("Mac audio capture stopped: \(error.localizedDescription)")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .audio, !isStopped, sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0, count <= 48_000,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        input.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0,
            frameCount: Int32(count), into: input.mutableAudioBufferList) == noErr else {
            fail("Could not read captured system audio."); return
        }
        if inputFormat != format {
            converter = AVAudioConverter(from: format, to: outputFormat)
            inputFormat = format
        }
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(ceil(Double(count) * 48_000 / format.sampleRate) + 256)) else {
            fail("Unsupported system audio format."); return
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        guard status != .error else { fail(error?.localizedDescription ?? "Audio conversion failed."); return }
        guard output.frameLength > 0,
              let data = output.audioBufferList.pointee.mBuffers.mData else { return }
        let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                          count: Int(output.frameLength) * 2)
        let packets = frameizer.process(interleavedSamples: samples).map { payload in
            defer { sequence &+= 1 }
            return RelayPacket(type: .audio, sequence: sequence, payload: payload)
        }
        guard !packets.isEmpty else { return }
        guard handoff.wait(timeout: .now()) == .success else {
            fail("Relay cannot keep up with live audio. Stop heavy work on the Mac and retry."); return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.handoff.signal() }
            if !self.isStopped { self.onPackets(packets) }
        }
    }

    private func fail(_ message: String) {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onFailure(message) }
        Task { @MainActor in if let stream { try? await stream.stopCapture() } }
    }

    private enum CaptureError: LocalizedError {
        case noDisplay
        var errorDescription: String? { "Connect an active display to capture Mac system audio." }
    }
}
