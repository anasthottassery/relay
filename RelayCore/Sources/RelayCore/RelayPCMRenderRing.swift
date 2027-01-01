import Foundation
import Synchronization

/// One producer and one render consumer. Storage is allocated once; rendering
/// uses only bounded copies, zero fill and lock-free integer atomics.
@available(macOS 15, iOS 18, *)
public final class RelayPCMRenderRing: @unchecked Sendable {
    public let channelCount: Int
    public let maximumFrames: Int
    private let framesPerPacket: Int
    private let baseTargetFrames: Int
    private var videoMode = false // fixed at construction
    private var repairs: RelayPCMRepairs?
    private var protectedLookahead = 0 // render consumer only
    public var repairedTailPackets: UInt64 { repairs?.appliedTails ?? 0 }
    public var repairedTailFrames: UInt64 { repairs?.appliedTailFrames ?? 0 }
    public var repairedWholePackets: UInt64 { repairs?.appliedWhole ?? 0 }
    public var repairedPartialPackets: UInt64 { repairs?.appliedPartial ?? 0 }
    private let firstPrime = Atomic<Int>(0)
    public var firstPrimeFrames: Int { firstPrime.load(ordering: .relaxed) }
    private let storageMask: UInt64
    private let samples: UnsafeMutablePointer<Float>
    private let written = Atomic<UInt64>(0)
    private let read = Atomic<UInt64>(0)
    private let discardThrough = Atomic<UInt64>(0)
    private var appliedDiscard: UInt64 = 0 // render consumer only
    private let rendered = Atomic<UInt64>(0)
    private let silence = Atomic<UInt64>(0)
    private let underruns = Atomic<UInt64>(0)
    private let quantum = Atomic<Int>(0)
    private let target: Atomic<Int>
    // Consumer-only state; neither the producer nor UI reads these directly.
    private var primed = false
    private var renderTarget: Int
    private let correctClockDrift: Bool
    private let coefficients: [Float]
    private var clock = RelayClockDiscipline()
    private var fractionalPosition: Double = 0
    private let correction = Atomic<Int>(0)
    private let catchingUp = Atomic<Bool>(false)
    private let consumed = Atomic<UInt64>(0)
    private static let taps = 32
    private static let phases = 256

    /// Actual live settings, shared by the iOS player and timing simulations.
    public convenience init(channelCount: Int, framesPerPacket: Int, priority: RelayPlaybackPriority,
                            recoverLateTails: Bool = false) {
        self.init(channelCount: channelCount, framesPerPacket: framesPerPacket,
                  targetPackets: priority == .video ? 2 : 4, maximumPackets: 24, correctClockDrift: true)
        videoMode = priority == .video
        if videoMode {
            repairs = RelayPCMRepairs(packetFrames: framesPerPacket, channels: channelCount,
                                      ringFrames: maximumFrames, allowTails: recoverLateTails)
        }
    }

    public init(channelCount: Int, framesPerPacket: Int, targetPackets: Int = 4,
                maximumPackets: Int = 12, correctClockDrift: Bool = false) {
        precondition((1...2).contains(channelCount) && framesPerPacket > 0 && framesPerPacket <= 480)
        precondition(targetPackets > 0 && maximumPackets >= targetPackets && maximumPackets <= 64)
        self.channelCount = channelCount
        self.framesPerPacket = framesPerPacket
        self.correctClockDrift = correctClockDrift
        // Allocate and calculate the interpolation bank before the audio thread
        // starts. One shared phase for every channel preserves stereo alignment.
        coefficients = correctClockDrift ? Self.makeCoefficients() : []
        maximumFrames = framesPerPacket * maximumPackets
        baseTargetFrames = min(maximumFrames, framesPerPacket * targetPackets + (correctClockDrift ? Self.taps : 0))
        renderTarget = baseTargetFrames
        target = Atomic(baseTargetFrames)
        var storageFrames = 1
        while storageFrames < maximumFrames + Self.taps { storageFrames *= 2 }
        storageMask = UInt64(storageFrames - 1)
        samples = .allocate(capacity: storageFrames * channelCount)
        samples.initialize(repeating: 0, count: storageFrames * channelCount)
    }

    deinit { samples.deallocate() }

    /// Only a successful, full-sized deadline write can reserve a repair.
    public func write(_ output: RelayDeadlinePlayout.Output) -> Bool {
        let packet = output.packet
        guard packet.payload.count == framesPerPacket * channelCount * 4 else { return false }
        let start = written.load(ordering: .relaxed)
        let accepted = write(packet.payload, catchingUp: packet.isCatchingUp)
        #if DEBUG
        if output.concealed {
            repairs?.trace.wrote(packet.sequence, start: start, partial: output.retainedPartialFrames > 0, accepted: accepted)
        }
        #endif
        guard accepted else { return false }
        if output.concealed { repairs?.remember(output, start: start) }
        return true
    }

    /// Producer only. Never enqueue a late packet as new playback.
    public func offerRepair(_ packet: RelayPacket) -> Bool {
        let queued = repairs?.offer(packet, tail: read.load(ordering: .acquiring)) ?? false
        #if DEBUG
        repairs?.trace.offered(packet.sequence, result: queued ? .queued : .refused)
        #endif
        return queued
    }

    #if DEBUG
    public func traceTreatment(_ sequence: UInt32, kind: RelayPCMConcealment.Kind) {
        repairs?.trace.treatment(sequence, kind: kind)
    }

    public func traceExpiredOffer(_ sequence: UInt32) {
        repairs?.trace.offered(sequence, result: .expired)
    }

    /// Only after detaching the producer and stopping the audio engine.
    public func stoppedPacketTrace() -> RelayPacketRender? {
        repairs?.trace.snapshot(tail: read.load(ordering: .acquiring), frames: framesPerPacket)
    }
    #endif

    /// Producer only. A full ring refuses the entire new packet; it never moves
    /// the consumer cursor or overwrites samples that the audio thread may read.
    public func write(_ interleaved: Data, catchingUp: Bool = false) -> Bool {
        let bytesPerFrame = channelCount * MemoryLayout<Float>.size
        guard !interleaved.isEmpty, interleaved.count % bytesPerFrame == 0 else { return false }
        let frameCount = interleaved.count / bytesPerFrame
        guard frameCount <= framesPerPacket else { return false }
        let head = written.load(ordering: .relaxed)
        let occupied = head &- read.load(ordering: .acquiring)
        guard occupied <= UInt64(maximumFrames - frameCount) else { return false }
        // Wire PCM and ring storage are already interleaved Float32. Copy raw
        // bytes so even a slice with an unaligned base needs no Float binding.
        let offset = Int(head & storageMask)
        let firstBytes = min(frameCount, Int(storageMask) + 1 - offset) * bytesPerFrame
        interleaved.withUnsafeBytes { bytes in
            // A nonempty buffer is guaranteed by the input checks above.
            let source = bytes.baseAddress!
            let start = UnsafeMutableRawPointer(samples)
            start.advanced(by: offset * bytesPerFrame).copyMemory(from: source, byteCount: firstBytes)
            if firstBytes < bytes.count {
                start.copyMemory(from: source.advanced(by: firstBytes), byteCount: bytes.count - firstBytes)
            }
        }
        self.catchingUp.store(catchingUp, ordering: .relaxed)
        written.store(head &+ UInt64(frameCount), ordering: .releasing)
        return true
    }

    /// Producer only. The consumer owns the read cursor. Publish a boundary
    /// so samples written after this call survive the next render callback.
    public func requestDiscard() {
        repairs?.forgetHoles()
        discardThrough.store(written.load(ordering: .relaxed), ordering: .releasing)
    }

    private func applyPendingDiscard() {
        let cutoff = discardThrough.load(ordering: .acquiring)
        guard cutoff != appliedDiscard else { return }
        appliedDiscard = cutoff
        protectedLookahead = 0
        let tail = read.load(ordering: .relaxed)
        // A callback already in progress may have consumed past the boundary.
        if cutoff &- tail <= UInt64(maximumFrames) {
            #if DEBUG
            if cutoff > tail { repairs?.trace.rendered(.discard(start: tail, end: cutoff)) }
            #endif
            read.store(cutoff, ordering: .releasing)
        }
        primed = false
        renderTarget = baseTargetFrames
        fractionalPosition = 0
        clock.reset()
        correction.store(0, ordering: .relaxed)
    }

    /// Consumer only. Caller provides planar Float32 output with frameCount
    /// capacity in each channel. No allocation, locks, logging or dispatch here.
    @discardableResult
    public func render(frameCount: Int, left: UnsafeMutablePointer<Float>,
                       right: UnsafeMutablePointer<Float>? = nil) -> Int {
        guard frameCount > 0 else { return 0 }
        applyPendingDiscard()
        left.update(repeating: 0, count: frameCount)
        right?.update(repeating: 0, count: frameCount)
        quantum.store(max(quantum.load(ordering: .relaxed), frameCount), ordering: .relaxed)
        let desired: Int
        if frameCount >= maximumFrames {
            desired = maximumFrames
        } else if videoMode {
            // Cover the actual render request, one packet interval, a half
            // interval of scheduling margin and the interpolation lookahead.
            desired = min(maximumFrames, frameCount + framesPerPacket * 3 / 2 + Self.taps)
        } else {
            let packets = (frameCount + framesPerPacket - 1) / framesPerPacket + (correctClockDrift ? 3 : 2)
            desired = min(maximumFrames, packets * framesPerPacket + (correctClockDrift ? Self.taps : 0))
        }
        if desired > renderTarget { clock.reset() }
        renderTarget = max(renderTarget, desired)
        target.store(renderTarget, ordering: .relaxed)
        let tail = read.load(ordering: .relaxed)
        repairs?.apply(to: samples, mask: storageMask, tail: tail, lookahead: protectedLookahead)
        let available = Int(written.load(ordering: .acquiring) &- tail)
        if !primed {
            guard available >= renderTarget else {
                silence.wrappingAdd(UInt64(frameCount), ordering: .relaxed)
                return 0
            }
            if firstPrime.load(ordering: .relaxed) == 0 { firstPrime.store(available, ordering: .relaxed) }
            primed = true
        }
        if correctClockDrift {
            return renderCorrected(frameCount: frameCount, available: available, tail: tail, left: left, right: right)
        }
        let count = min(frameCount, available)
        for frame in 0..<count {
            let offset = Int((tail &+ UInt64(frame)) & storageMask) * channelCount
            left[frame] = samples[offset]
            if channelCount == 2 { right?[frame] = samples[offset + 1] }
        }
        read.store(tail &+ UInt64(count), ordering: .releasing)
        rendered.wrappingAdd(UInt64(count), ordering: .relaxed)
        consumed.wrappingAdd(UInt64(count), ordering: .relaxed)
        if count < frameCount {
            silence.wrappingAdd(UInt64(frameCount - count), ordering: .relaxed)
            underruns.wrappingAdd(1, ordering: .relaxed)
            primed = false
        }
        return count
    }

    private func renderCorrected(frameCount: Int, available: Int, tail: UInt64,
                                 left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) -> Int {
        let ppm = clock.update(errorPackets: Double(available - renderTarget) / Double(framesPerPacket),
                               elapsedSeconds: Double(frameCount) / Double(framesPerPacket * 100))
        correction.store(Int(ppm.rounded()), ordering: .relaxed)
        // Match the faster deadline cadence. Otherwise recovered delay
        // would simply move into this queue. Leave drift feedback independent.
        let fraction = catchingUp.load(ordering: .relaxed) ? RelayLiveMediaBuffering.catchUpStep : 0
        let step = (1 + ppm / 1_000_000) / (1 - fraction)
        var position = fractionalPosition
        var outputCount = 0
        // A bounded windowed-sinc interpolator. No allocations, locks, dispatch
        // or transcendental math occur here. Keep lookahead unread for next call.
        while outputCount < frameCount {
            let base = Int(position)
            guard base + Self.taps <= available else { break }
            let phase = min(Self.phases - 1, Int((position - Double(base)) * Double(Self.phases)))
            var l: Float = 0, r: Float = 0
            for tap in 0..<Self.taps {
                let offset = Int((tail &+ UInt64(base + tap)) & storageMask) * channelCount
                let weight = coefficients[phase * Self.taps + tap]
                l += samples[offset] * weight
                if channelCount == 2 { r += samples[offset + 1] * weight }
            }
            left[outputCount] = l
            right?[outputCount] = r
            outputCount += 1
            position += step
        }
        // The last interpolation window extends beyond the read cursor.
        // Protect the entire filter width even when rounding advances by zero.
        if outputCount > 0 { protectedLookahead = Self.taps }
        let inputCount = Int(position)
        fractionalPosition = position - Double(inputCount)
        read.store(tail &+ UInt64(inputCount), ordering: .releasing)
        consumed.wrappingAdd(UInt64(inputCount), ordering: .relaxed)
        rendered.wrappingAdd(UInt64(outputCount), ordering: .relaxed)
        if outputCount < frameCount {
            silence.wrappingAdd(UInt64(frameCount - outputCount), ordering: .relaxed)
            underruns.wrappingAdd(1, ordering: .relaxed)
            primed = false
            clock.reset()
            correction.store(0, ordering: .relaxed)
        }
        return outputCount
    }

    private static func makeCoefficients() -> [Float] {
        var result = [Float](repeating: 0, count: taps * phases)
        for phase in 0..<phases {
            var sum: Double = 0
            for tap in 0..<taps {
                let x = Double(tap - (taps / 2 - 1)) - Double(phase) / Double(phases)
                // Slight roll-off provides an anti-alias margin for ±2000 ppm.
                let argument = Double.pi * x * 0.96
                let sinc = abs(argument) < 1e-12 ? 0.96 : sin(argument) / (Double.pi * x)
                let window = 0.42 - 0.5 * cos(2 * Double.pi * Double(tap) / Double(taps - 1))
                    + 0.08 * cos(4 * Double.pi * Double(tap) / Double(taps - 1))
                let weight = sinc * window
                result[phase * taps + tap] = Float(weight)
                sum += weight
            }
            for tap in 0..<taps { result[phase * taps + tap] /= Float(sum) }
        }
        return result
    }

    /// Approximate cross-thread snapshot. Read only on a non-realtime worker.
    public func snapshot() -> RelayPCMRenderSnapshot {
        let head = written.load(ordering: .acquiring)
        let tail = read.load(ordering: .acquiring)
        return RelayPCMRenderSnapshot(renderedFrames: rendered.load(ordering: .relaxed),
            silenceFrames: silence.load(ordering: .relaxed), underruns: underruns.load(ordering: .relaxed),
            maximumQuantumFrames: quantum.load(ordering: .relaxed),
            targetFrames: target.load(ordering: .relaxed),
            queuedFrames: Int(min(UInt64(maximumFrames), head &- tail)),
            consumedFrames: consumed.load(ordering: .relaxed), correctionPPM: correction.load(ordering: .relaxed))
    }
}

public struct RelayPCMRenderSnapshot: Sendable {
    public var renderedFrames: UInt64 = 0
    public var silenceFrames: UInt64 = 0
    public var underruns: UInt64 = 0
    public var maximumQuantumFrames: Int = 0
    public var targetFrames: Int = 0
    public var queuedFrames: Int = 0
    public var consumedFrames: UInt64 = 0
    public var correctionPPM: Int = 0
    public init() {}
    fileprivate init(renderedFrames: UInt64, silenceFrames: UInt64, underruns: UInt64,
                     maximumQuantumFrames: Int, targetFrames: Int, queuedFrames: Int,
                     consumedFrames: UInt64, correctionPPM: Int) {
        self.renderedFrames = renderedFrames; self.silenceFrames = silenceFrames
        self.underruns = underruns; self.maximumQuantumFrames = maximumQuantumFrames
        self.targetFrames = targetFrames; self.queuedFrames = queuedFrames
        self.consumedFrames = consumedFrames; self.correctionPPM = correctionPPM
    }
}
