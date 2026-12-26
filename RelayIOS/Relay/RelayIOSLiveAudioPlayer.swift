import AVFoundation
import Foundation
import RelayCore

/// Live audio is pulled by the engine. Control, PCM writes and metrics remain on
/// the worker; the render block never waits for dispatch or player completions.
nonisolated final class RelayIOSLiveAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.ios.live-playback", qos: .userInitiated)
    private let metrics: RelayMetricsCollector
    private var engine: AVAudioEngine?
    private var ring: RelayPCMRenderRing?
    private var format: RelayAudioFormat?
    private var ownsSession = false
    private var last = RelayPCMRenderSnapshot()
    private var lastWhole: UInt64 = 0
    private var lastPartial: UInt64 = 0
    private var nextObservation: UInt64 = 0
    private var context: [String: String] = [:]

    init(metrics: RelayMetricsCollector) { self.metrics = metrics }

    func start(format: RelayAudioFormat, priority: RelayPlaybackPriority) throws {
        try queue.sync {
            stopLocked()
            guard format.isValidForRelayV1,
                  let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                    sampleRate: Double(format.sampleRateHz),
                    channels: AVAudioChannelCount(format.channelCount), interleaved: false) else {
                throw PlaybackError.invalidFormat
            }
            let preference: TimeInterval? = priority == .video ? 0.005 : nil
            try RelayAudioSessionCoordinator.shared.acquirePlayback(preferredIO: preference)
            ownsSession = true
            let ring = RelayPCMRenderRing(channelCount: Int(format.channelCount),
                framesPerPacket: Int(format.framesPerPacket), priority: priority)
            let engine = AVAudioEngine()
            let source = AVAudioSourceNode(format: audioFormat) { [ring] silence, _, count, output in
                let buffers = UnsafeMutableAudioBufferListPointer(output)
                let frames = Int(count)
                guard buffers.count == ring.channelCount,
                      buffers[0].mNumberChannels == 1,
                      Int(buffers[0].mDataByteSize) >= frames * 4,
                      let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return -50 }
                var right: UnsafeMutablePointer<Float>?
                if ring.channelCount == 2 {
                    guard buffers[1].mNumberChannels == 1,
                          Int(buffers[1].mDataByteSize) >= frames * 4,
                          let data = buffers[1].mData else { return -50 }
                    right = data.assumingMemoryBound(to: Float.self)
                }
                let copied = ring.render(frameCount: frames, left: left, right: right)
                silence.pointee = ObjCBool(copied == 0)
                return noErr
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: audioFormat)
            do { try engine.start() }
            catch {
                engine.stop()
                RelayAudioSessionCoordinator.shared.releasePlayback()
                ownsSession = false
                throw error
            }
            self.engine = engine; self.ring = ring; self.format = format
            last = RelayPCMRenderSnapshot(); nextObservation = 0
            lastWhole = 0; lastPartial = 0
            context = ["playbackImplementation": "AVAudioSourceNode / bounded SPSC PCM ring",
                       "desiredIOBufferMilliseconds": preference == nil ? "system" : "5"]
            observe(force: true)
        }
    }

    func enqueue(_ output: RelayDeadlinePlayout.Output) {
        let began = DispatchTime.now().uptimeNanoseconds
        let timing: (wait: UInt64, copy: UInt64)? = queue.sync {
            let entered = DispatchTime.now().uptimeNanoseconds
            guard let ring, let format, output.packet.payload.count == format.maximumPayloadBytes else {
                metrics.recordAudioScheduleFailure(); return nil
            }
            let beforeWrite = DispatchTime.now().uptimeNanoseconds
            let written = ring.write(output)
            let afterWrite = DispatchTime.now().uptimeNanoseconds
            if !written {
                metrics.recordPlaybackBufferOverflow(chunkCount: 1, frameCount: Int(format.framesPerPacket))
            }
            observe(force: false)
            return (entered - began, afterWrite - beforeWrite)
        }
        if let timing {
            metrics.recordPlaybackHandoff(queueWait: timing.wait, pcmWrite: timing.copy,
                total: DispatchTime.now().uptimeNanoseconds - began)
        }
    }

    func offerRepair(_ packet: RelayPacket, validThrough expiry: UInt64) {
        queue.sync {
            guard let ring, DispatchTime.now().uptimeNanoseconds <= expiry,
                  ring.offerRepair(packet) else { return }
            metrics.recordMediaEvent(.lateRepairSubmissions)
        }
    }

    func discardBufferedAudio() { queue.sync { ring?.requestDiscard() } }

    func stop() { queue.sync { stopLocked() } }

    func isStoppedEngine(_ identifier: ObjectIdentifier) -> Bool {
        queue.sync { engine.map { ObjectIdentifier($0) == identifier && !$0.isRunning } ?? false }
    }

    func diagnosticContext() -> [String: String] {
        queue.sync { observe(force: true); return context }
    }

    private func stopLocked() {
        engine?.stop()
        observe(force: true)
        if ring != nil {
            metrics.recordPlaybackBufferSample(occupancyFrames: 0,
                targetFrames: last.targetFrames, arrivalJitterEstimateNanoseconds: 0)
        }
        engine = nil; ring = nil; format = nil
        if ownsSession {
            RelayAudioSessionCoordinator.shared.releasePlayback()
            ownsSession = false
        }
    }

    private func observe(force: Bool) {
        guard let ring else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard force || now >= nextObservation else { return }
        nextObservation = now + 250_000_000
        let current = ring.snapshot()
        let whole = ring.repairedWholePackets, partial = ring.repairedPartialPackets
        metrics.recordMediaEvent(.repairedWholePackets, count: whole - lastWhole)
        metrics.recordMediaEvent(.repairedPartialPackets, count: partial - lastPartial)
        lastWhole = whole; lastPartial = partial
        metrics.recordMediaEvent(.renderedFrames, count: current.renderedFrames - last.renderedFrames)
        metrics.recordMediaEvent(.renderSilenceFrames, count: current.silenceFrames - last.silenceFrames)
        metrics.recordPlaybackUnderrun(count: current.underruns - last.underruns)
        if last.targetFrames > 0, current.targetFrames != last.targetFrames {
            metrics.recordPlaybackBufferTargetAdjustment(previousTargetFrames: last.targetFrames,
                newTargetFrames: current.targetFrames)
        }
        metrics.recordPlaybackBufferSample(occupancyFrames: current.queuedFrames,
            targetFrames: current.targetFrames, arrivalJitterEstimateNanoseconds: 0)
        let session = AVAudioSession.sharedInstance()
        let duration = session.ioBufferDuration
        context["renderFirstPrimeFrames"] = String(ring.firstPrimeFrames)
        context["sessionOutputLatencyMilliseconds"] = String(session.outputLatency * 1_000)
        context["sessionIOBufferMilliseconds"] = String(duration * 1_000)
        context["sessionOutputType"] = session.currentRoute.outputs.first?.portType.rawValue ?? "unknown"
        if duration.isFinite, duration > 0 {
            metrics.recordTiming(.audioHardwareIOBufferDuration,
                nanoseconds: UInt64(min(duration * 1_000_000_000, Double(Int64.max))))
        }
        context["maximumRenderQuantumFrames"] = String(current.maximumQuantumFrames)
        context["renderRingCapacityFrames"] = String(ring.maximumFrames)
        context["renderRingTargetFrames"] = String(current.targetFrames)
        context["renderClockCorrectionPPM"] = String(current.correctionPPM)
        context["renderConsumedSourceFrames"] = String(current.consumedFrames)
        context["renderResampler"] = "32-tap / 256-phase windowed sinc; bounded occupancy feedback"
        last = current
        metrics.recordTiming(.audioPlaybackObservation, nanoseconds: DispatchTime.now().uptimeNanoseconds - now)
    }

    private enum PlaybackError: Error { case invalidFormat }
}
