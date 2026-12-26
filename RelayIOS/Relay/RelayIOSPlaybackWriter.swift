import Foundation
import RelayCore

/// The receiver produces one ordered stream of writes, repairs and discards.
/// This queue never calls back synchronously into the engine or its observer.
nonisolated final class RelayIOSPlaybackWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.ios.pcm-writer", qos: .userInitiated)
    private let metrics: RelayMetricsCollector
    private let observationInterval: UInt64
    private var ring: RelayPCMRenderRing?
    private var format: RelayAudioFormat?
    private var observations: DispatchSourceUserDataAdd?
    private var nextObservation: UInt64 = 0

    init(metrics: RelayMetricsCollector, observationInterval: UInt64 = 250_000_000) {
        self.metrics = metrics
        self.observationInterval = observationInterval
    }

    func attach(_ ring: RelayPCMRenderRing, format: RelayAudioFormat,
                observationQueue: DispatchQueue, sample: @escaping @Sendable () -> Void) {
        queue.sync {
            observations?.cancel()
            let source = DispatchSource.makeUserDataAddSource(queue: observationQueue)
            source.setEventHandler(handler: sample)
            self.ring = ring
            self.format = format
            observations = source
            nextObservation = DispatchTime.now().uptimeNanoseconds + observationInterval
            source.activate()
        }
    }

    func detach() {
        queue.sync {
            observations?.cancel()
            observations = nil
            ring = nil
            format = nil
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
            // Coalesce slow samples. A blocked observer cannot accumulate work
            // proportional to the number of packets. Idle streams have no timer.
            if afterWrite >= nextObservation {
                nextObservation = afterWrite + observationInterval
                observations?.add(data: 1)
            }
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
}
