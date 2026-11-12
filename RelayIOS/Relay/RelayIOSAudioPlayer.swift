import AVFoundation
import Foundation
import RelayCore

/// Owns one bounded playback stream. All mutable state and AVAudioEngine operations
/// are serialized on `playbackQueue`; the render completion only enqueues a small
/// state update onto that queue.
nonisolated final class RelayIOSAudioPlayer: @unchecked Sendable {
    private let playbackQueue = DispatchQueue(label: "relay.ios.playback", qos: .userInitiated)
    private var measurePacketArrival = true
    private var hardwareTargetFrames = 0
    private var nextHardwareObservation: UInt64 = 0
    private var lastRenderCompletion: UInt64?

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var avAudioFormat: AVAudioFormat?
    private var wireFormat: RelayAudioFormat?
    private var metrics: RelayMetricsCollector?

    private var bufferConfiguration = RelayPlaybackBufferConfiguration.relayV1Default
    private var controller: RelayAdaptiveBufferController?
    private var pendingQueue: RelayBoundedPlaybackQueue?
    private var scheduledFrameCount = 0
    private var lastPacketArrivalNanoseconds: UInt64?
    private var streamIsActive = false
    private var playbackHasStarted = false
    private var ownsAudioSessionLease = false
    private var generation: UInt64 = 0

    init(metrics: RelayMetricsCollector) {
        self.metrics = metrics
    }

    func attach(metrics: RelayMetricsCollector) {
        playbackQueue.sync {
            self.metrics = metrics
        }
    }

    func start(
        format: RelayAudioFormat,
        bufferConfiguration: RelayPlaybackBufferConfiguration = .relayV1Default,
        measureArrival: Bool = true
    ) throws {
        guard format.isValidForRelayV1,
              bufferConfiguration.isValid,
              let avFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(format.sampleRateHz),
                channels: AVAudioChannelCount(format.channelCount),
                interleaved: false
              ) else {
            throw RelayAudioPlaybackError.invalidFormat
        }

        try playbackQueue.sync {
            stopLocked()
            measurePacketArrival = measureArrival
            try RelayAudioSessionCoordinator.shared.acquirePlayback()
            ownsAudioSessionLease = true
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: avFormat)

            do {
                try engine.start()
            } catch {
                engine.stop()
                RelayAudioSessionCoordinator.shared.releasePlayback()
                ownsAudioSessionLease = false
                throw error
            }

            self.audioEngine = engine
            self.playerNode = player
            self.avAudioFormat = avFormat
            self.wireFormat = format
            self.bufferConfiguration = bufferConfiguration
            let controller = RelayAdaptiveBufferController(
                format: format,
                configuration: bufferConfiguration
            )
            self.controller = controller
            self.pendingQueue = RelayBoundedPlaybackQueue(
                maximumFrames: controller.maximumTargetFrames
            )
            scheduledFrameCount = 0
            lastPacketArrivalNanoseconds = nil
            streamIsActive = true
            playbackHasStarted = false
            updateHardwareSchedulingBudget(now: DispatchTime.now().uptimeNanoseconds)
            recordBufferState()
            print(
                "Relay audio player started:",
                format.description,
                "initial target:",
                schedulingTargetFrames,
                "frames; maximum:",
                controller.maximumTargetFrames
            )
        }
    }

    /// Enqueues one validated PCM payload. Audio is scheduled only up to the
    /// current target; pending plus scheduled frames never exceed the configured cap.
    func enqueue(_ data: Data) {
        playbackQueue.sync {
            guard playerNode != nil,
                  avAudioFormat != nil,
                  let wireFormat,
                  var controller,
                  var pendingQueue,
                  data.count > 0,
                  data.count % wireFormat.bytesPerFrame == 0,
                  data.count <= wireFormat.maximumPayloadBytes else {
                metrics?.recordAudioScheduleFailure()
                print("Audio payload does not match the negotiated PCM format")
                return
            }

            let frameCount = data.count / wireFormat.bytesPerFrame
            let now = DispatchTime.now().uptimeNanoseconds
            updateHardwareSchedulingBudget(now: now)
            if measurePacketArrival, let previousArrival = lastPacketArrivalNanoseconds, now >= previousArrival {
                let interval = now - previousArrival
                let adjustment = controller.observeArrival(
                    intervalNanoseconds: interval,
                    currentOccupancyFrames: currentOccupancyFrames
                )
                metrics?.recordPlaybackArrivalInterval(
                    nanoseconds: interval,
                    jitterEstimateNanoseconds: controller.arrivalJitterEstimateNanoseconds
                )
                apply(adjustment)
            }
            lastPacketArrivalNanoseconds = now

            let result = pendingQueue.enqueue(
                RelayPlaybackChunk(data: data, frameCount: frameCount),
                scheduledFrames: scheduledFrameCount
            )
            if result.droppedChunkCount > 0 {
                metrics?.recordPlaybackBufferOverflow(
                    chunkCount: result.droppedChunkCount,
                    frameCount: result.droppedFrameCount
                )
            }
            self.controller = controller
            self.pendingQueue = pendingQueue
            recordBufferState()
            guard result.accepted else {
                pumpPlayback()
                return
            }
            pumpPlayback()

        }
    }

    func endStream() {
        playbackQueue.sync {
            streamIsActive = false
            pumpPlayback(flushShortStream: true)
            finishStreamIfDrained()
        }
    }

    func stop() {
        playbackQueue.sync {
            stopLocked()
        }
    }

    private var currentOccupancyFrames: Int {
        scheduledFrameCount + (pendingQueue?.queuedFrames ?? 0)
    }

    private func pumpPlayback(flushShortStream: Bool = false) {
        guard let playerNode,
              let avAudioFormat,
              let wireFormat,
              var pendingQueue,
              controller != nil else { return }

        while scheduledFrameCount < schedulingTargetFrames,
              let chunk = pendingQueue.dequeue() {
            guard let buffer = makeBuffer(
                chunk.data,
                frameCount: chunk.frameCount,
                format: avAudioFormat,
                wireFormat: wireFormat
            ) else {
                metrics?.recordAudioScheduleFailure()
                continue
            }

            scheduledFrameCount += chunk.frameCount
            metrics?.recordAudioBufferScheduled(frameCount: chunk.frameCount)
            let scheduledGeneration = generation
            playerNode.scheduleBuffer(
                buffer,
                completionCallbackType: .dataRendered
            ) { [weak self] _ in
                guard let self else { return }
                self.playbackQueue.async { [weak self] in
                    self?.didRender(frameCount: chunk.frameCount, generation: scheduledGeneration)
                }
            }
            self.pendingQueue = pendingQueue
            recordBufferState()
        }
        self.pendingQueue = pendingQueue
        if !playbackHasStarted,
           (currentOccupancyFrames >= schedulingTargetFrames
            || (!streamIsActive && flushShortStream && currentOccupancyFrames > 0)) {
            playerNode.play()
            playbackHasStarted = true
        }

        recordBufferState()
        finishStreamIfDrained()
    }

    private func didRender(frameCount: Int, generation completedGeneration: UInt64) {
        guard generation == completedGeneration else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if let previous = lastRenderCompletion {
            metrics?.recordTiming(.audioRenderCompletionInterval, nanoseconds: now - previous)
        }
        lastRenderCompletion = now
        scheduledFrameCount = max(0, scheduledFrameCount - frameCount)

        if streamIsActive,
           playbackHasStarted,
           scheduledFrameCount == 0,
           pendingQueue?.isEmpty == true {
            metrics?.recordPlaybackUnderrun()
            if var controller {
                let adjustment = controller.observeUnderrun()
                apply(adjustment)
                self.controller = controller
            }
            playerNode?.pause()
            playbackHasStarted = false
        }

        recordBufferState()
        pumpPlayback()
        finishStreamIfDrained()
    }

    private func apply(
        _ adjustment: RelayPlaybackBufferAdjustment?
    ) {
        guard let adjustment else { return }
        metrics?.recordPlaybackBufferTargetAdjustment(
            previousTargetFrames: adjustment.previousTargetFrames,
            newTargetFrames: adjustment.newTargetFrames
        )
        print(
            "Relay playback target changed:",
            adjustment.previousTargetFrames,
            "→",
            adjustment.newTargetFrames,
            "frames (\(adjustment.reason.rawValue))"
        )
    }

    private var schedulingTargetFrames: Int {
        max(controller?.targetFrames ?? 0, hardwareTargetFrames)
    }

    private func updateHardwareSchedulingBudget(now: UInt64) {
        // The DTLS path already handles arrival jitter before the player. Observe
        // hardware separately; a regular timer does not imply a 10 ms render cycle.
        guard !measurePacketArrival, now >= nextHardwareObservation,
              let wireFormat, let controller else { return }
        nextHardwareObservation = now + 250_000_000
        let duration = AVAudioSession.sharedInstance().ioBufferDuration
        guard duration.isFinite, duration > 0 else { return }
        metrics?.recordTiming(.audioHardwareIOBufferDuration,
            nanoseconds: UInt64(min(duration * 1_000_000_000, Double(Int64.max))))
        let target = RelayPlaybackSchedulingBudget.targetFrames(ioBufferDuration: duration,
            wireSampleRate: Double(wireFormat.sampleRateHz),
            framesPerPacket: Int(wireFormat.framesPerPacket),
            baseTargetFrames: controller.targetFrames, maximumFrames: controller.maximumTargetFrames)
        // Latch the high-water requirement until stop. Rapid foreground/background
        // transitions must not repeatedly shrink and refill the scheduling window.
        let previous = schedulingTargetFrames
        hardwareTargetFrames = max(hardwareTargetFrames, target)
        if schedulingTargetFrames != previous {
            metrics?.recordPlaybackBufferTargetAdjustment(previousTargetFrames: previous,
                newTargetFrames: schedulingTargetFrames)
        }
    }

    private func recordBufferState() {
        guard let controller else { return }
        metrics?.recordPlaybackBufferSample(
            occupancyFrames: currentOccupancyFrames,
            targetFrames: schedulingTargetFrames,
            arrivalJitterEstimateNanoseconds: controller.arrivalJitterEstimateNanoseconds
        )
    }

    private func finishStreamIfDrained() {
        guard !streamIsActive,
              scheduledFrameCount == 0,
              pendingQueue?.isEmpty == true else { return }
        playerNode?.stop()
        audioEngine?.stop()
        releaseAudioSessionLease()
        playerNode = nil
        audioEngine = nil
        avAudioFormat = nil
        wireFormat = nil
        controller = nil
        pendingQueue = nil
        scheduledFrameCount = 0
        playbackHasStarted = false
        lastPacketArrivalNanoseconds = nil
        hardwareTargetFrames = 0
        nextHardwareObservation = 0
        lastRenderCompletion = nil
        generation &+= 1
        print("Relay audio stream drained")
    }

    private func stopLocked() {
        generation &+= 1
        playerNode?.stop()
        audioEngine?.stop()
        if let controller {
            metrics?.recordPlaybackBufferSample(
                occupancyFrames: 0,
                targetFrames: schedulingTargetFrames,
                arrivalJitterEstimateNanoseconds: controller.arrivalJitterEstimateNanoseconds
            )
        }
        playerNode = nil
        audioEngine = nil
        avAudioFormat = nil
        wireFormat = nil
        controller = nil
        pendingQueue = nil
        scheduledFrameCount = 0
        lastPacketArrivalNanoseconds = nil
        hardwareTargetFrames = 0
        nextHardwareObservation = 0
        lastRenderCompletion = nil
        streamIsActive = false
        playbackHasStarted = false
        releaseAudioSessionLease()
    }

    private func releaseAudioSessionLease() {
        guard ownsAudioSessionLease else { return }
        RelayAudioSessionCoordinator.shared.releasePlayback()
        ownsAudioSessionLease = false
    }

    private func makeBuffer(
        _ data: Data,
        frameCount: Int,
        format: AVAudioFormat,
        wireFormat: RelayAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard frameCount > 0,
              frameCount <= Int(wireFormat.framesPerPacket),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        guard data.count == frameCount * wireFormat.bytesPerFrame,
              let destination = buffer.floatChannelData,
              let channels = RelayPCMDeinterleaver.channels(from: data,
                  channelCount: Int(wireFormat.channelCount)) else {
            return nil
        }
        for channel in channels.indices {
            channels[channel].withUnsafeBufferPointer { samples in
                destination[channel].update(from: samples.baseAddress!, count: frameCount)
            }
        }
        return buffer
    }
}

private enum RelayAudioPlaybackError: LocalizedError {
    case invalidFormat

    var errorDescription: String? {
        "RelayIOS cannot create an audio player for the negotiated format."
    }
}
