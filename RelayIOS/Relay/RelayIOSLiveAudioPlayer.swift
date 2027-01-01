import AVFoundation
import Foundation
import RelayCore

/// The control queue owns the engine, session and report state. The writer
/// can keep publishing PCM even when the system takes time to return a route.
nonisolated final class RelayIOSLiveAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.ios.live-playback", qos: .userInitiated)
    private let metrics: RelayMetricsCollector
    private var engine: AVAudioEngine?
    private var ring: RelayPCMRenderRing?
    private let writer: RelayIOSPlaybackWriter
    private var ownsSession = false
    #if DEBUG
    private var traceStreamID: UUID?
    private var activation: RelayAudioSessionHistory.Activation?
    #endif
    private var last = RelayPCMRenderSnapshot()
    private var lastWhole: UInt64 = 0
    private var lastPartial: UInt64 = 0
    private var lastTails: UInt64 = 0
    private var lastTailFrames: UInt64 = 0
    private var context: [String: String] = [:]

    init(metrics: RelayMetricsCollector) {
        self.metrics = metrics
        writer = RelayIOSPlaybackWriter(metrics: metrics)
    }

    func start(format: RelayAudioFormat, priority: RelayPlaybackPriority, streamID: UUID?) throws {
        try queue.sync {
            stopLocked()
            guard format.isValidForRelayV1,
                  let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                    sampleRate: Double(format.sampleRateHz),
                    channels: AVAudioChannelCount(format.channelCount), interleaved: false) else {
                throw PlaybackError.invalidFormat
            }
            let preference: TimeInterval? = priority == .video ? 0.005 : nil
            let outcome = try RelayAudioSessionCoordinator.shared.acquirePlayback(preferredIO: preference)
            #if !DEBUG
            _ = outcome
            #endif
            ownsSession = true
            let ring = RelayPCMRenderRing(channelCount: Int(format.channelCount),
                framesPerPacket: Int(format.framesPerPacket), priority: priority, recoverLateTails: priority == .video)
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
            self.engine = engine; self.ring = ring
            #if DEBUG
            traceStreamID = streamID
            activation = .init(preference: outcome, requestedSeconds: preference)
            #endif
            last = RelayPCMRenderSnapshot()
            lastWhole = 0; lastPartial = 0
            lastTails = 0; lastTailFrames = 0
            context = ["playbackImplementation": "AVAudioSourceNode / bounded SPSC PCM ring",
                       "gapTreatment": priority == .video ? "tail-repair+causal-30ms-v1" : "original",
                       "desiredIOBufferMilliseconds": preference == nil ? "system" : "5"]
            observe()
            writer.attach(ring, format: format, priority: priority, observationQueue: queue) { [weak self, weak ring] in
                // Cancellation may race a previously submitted observation.
                guard let self, let ring, self.ring === ring else { return }
                self.observe()
            }
        }
    }

    func enqueue(_ output: RelayDeadlinePlayout.Output) { writer.enqueue(output) }

    func offerRepair(_ packet: RelayPacket, validThrough expiry: UInt64) {
        writer.offerRepair(packet, validThrough: expiry)
    }

    func discardBufferedAudio() { writer.discardBufferedAudio() }

    func stop() { queue.sync { stopLocked() } }

    func isStoppedEngine(_ identifier: ObjectIdentifier) -> Bool {
        queue.sync { engine.map { ObjectIdentifier($0) == identifier && !$0.isRunning } ?? false }
    }

    func diagnosticContext() -> [String: String] {
        queue.sync { observe(); return context }
    }

    private func stopLocked() {
        // Detach before the final snapshot. Transport has already paused or
        // drained its receiver, so a later start cannot inherit this producer.
        writer.detach()
        engine?.stop()
        observe(stopping: true)
        #if DEBUG
        if let traceStreamID, var activation, let ring {
            activation.finish(maximumQuantumFrames: last.maximumQuantumFrames, primeFrames: ring.firstPrimeFrames)
            metrics.recordStoppedSession(activation, streamID: traceStreamID)
        }
        activation = nil
        if let traceStreamID, let trace = ring?.stoppedPacketTrace() {
            metrics.recordStoppedRender(trace, streamID: traceStreamID)
        }
        traceStreamID = nil
        #endif
        if ring != nil {
            metrics.recordPlaybackBufferSample(occupancyFrames: 0,
                targetFrames: last.targetFrames, arrivalJitterEstimateNanoseconds: 0)
        }
        engine = nil; ring = nil
        if ownsSession {
            RelayAudioSessionCoordinator.shared.releasePlayback()
            ownsSession = false
        }
    }

    private func observe(stopping: Bool = false) {
        guard let ring else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let current = ring.snapshot()
        let whole = ring.repairedWholePackets, partial = ring.repairedPartialPackets
        metrics.recordMediaEvent(.repairedWholePackets, count: whole - lastWhole)
        metrics.recordMediaEvent(.repairedPartialPackets, count: partial - lastPartial)
        lastWhole = whole; lastPartial = partial
        let tails = ring.repairedTailPackets, frames = ring.repairedTailFrames
        metrics.recordMediaEvent(.repairedTailPackets, count: tails - lastTails)
        metrics.recordMediaEvent(.repairedTailFrames, count: frames - lastTailFrames)
        lastTails = tails; lastTailFrames = frames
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
        let latency = session.outputLatency
        context["sessionOutputLatencyMilliseconds"] = String(latency * 1_000)
        context["sessionIOBufferMilliseconds"] = String(duration * 1_000)
        let output = session.currentRoute.outputs.first?.portType.rawValue ?? "unknown"
        context["sessionOutputType"] = output
        #if DEBUG
        // The final render snapshot is useful after stop. A stopped engine's
        // session values do not describe active listening.
        if !stopping {
            activation?.observe(.init(outputType: output, rate: session.sampleRate,
                                      preferred: session.preferredIOBufferDuration,
                                      actual: duration, latency: latency))
        }
        #endif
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
