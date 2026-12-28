import Foundation

/// Deterministic 10 ms media clock. Caller supplies local monotonic time.
/// Missing packets advance as silence; late packets cannot hold the stream up.
public struct RelayDeadlinePlayout: Sendable {
    public enum Admission: Equatable { case accepted, duplicate, late, resynchronized }
    public struct Output: Sendable {
        public let packet: RelayPacket
        public let concealed: Bool
        package let retainedPartialFrames: Int
    }
    public private(set) var targetPackets: Int
    public let maximumTargetPackets: Int
    public private(set) var targetAdjustments: UInt64 = 0
    public private(set) var addedDelayNanoseconds: UInt64 = 0
    public let capacity: Int
    public let intervalNanoseconds: UInt64 = 10_000_000
    private let silence: Data
    private var packets: [UInt32: RelayPacket] = [:]
    private var expected: UInt32?
    private var deadline: UInt64 = 0
    private var lastPlayedSequence: UInt32?
    private var lastCompleteSequence: UInt32?
    private var previousOutput: RelayPacket?
    private var newestArrival: UInt32?
    private var consecutiveConcealed = 0
    private var starvationPackets: Int { min(capacity, 32) }
    private var recoveryCandidate: (sequence: UInt32, startedAt: UInt64, count: Int)?
    private var clock = RelayClockDiscipline()
    private let correctClockDrift: Bool
    private let reclaimDelay: Bool
    private let initialTarget: Int
    private var stableOutputs = 0
    private var catchUpProgress = 0
    private var observedArrival: UInt32?
    private var suppliedHorizon = 0
    public var clockCorrectionPPM: Double { clock.correctionPPM }
    public var queuedPackets: Int { packets.count }
    public private(set) var skippedDeadlines: UInt64 = 0

    public init(payloadBytes: Int, targetPackets: Int = 8, capacity: Int = 32,
                correctClockDrift: Bool = false, maximumTargetPackets: Int? = nil,
                reclaimDelay: Bool = false) {
        let maximum = maximumTargetPackets ?? targetPackets
        precondition(payloadBytes > 0 && targetPackets > 0 && maximum >= targetPackets && capacity > maximum)
        self.maximumTargetPackets = maximum
        self.targetPackets = targetPackets; self.capacity = capacity
        self.correctClockDrift = correctClockDrift
        self.initialTarget = targetPackets
        self.reclaimDelay = reclaimDelay && correctClockDrift
        silence = Data(repeating: 0, count: payloadBytes)
    }

    public mutating func insert(_ packet: RelayPacket, now: UInt64) -> Admission {
        guard packet.type == .audio, packet.payload.count == silence.count else { return .late }
        guard let expected else {
            anchor(packet, now: now)
            return .accepted
        }
        let distance = Int32(bitPattern: packet.sequence &- expected)
        let progresses = newestArrival.map { Int32(bitPattern: packet.sequence &- $0) > 0 } ?? true
        if progresses { newestArrival = packet.sequence }
        guard distance >= 0 else {
            if recoverAfterCapturePause(packet, now: now) { return .resynchronized }
            // Do not learn jitter from replayed/reordered old audio, packet absence,
            // or a producer that has stopped its sequence clock for a long time.
            if progresses, consecutiveConcealed < starvationPackets,
               lastCompleteSequence.map({ Int32(bitPattern: packet.sequence &- $0) > 0 }) ?? true {
                growTarget(forLateDistance: distance, now: now)
            }
            return .late
        }
        if Int(distance) >= capacity {
            // Recover fresh audio after a long outage/clock divergence instead
            // of replaying the stale backlog. Rebuffer once for this new anchor.
            anchor(packet, now: now)
            return .resynchronized
        }
        guard packets[packet.sequence] == nil else { return .duplicate }
        recoveryCandidate = nil
        packets[packet.sequence] = packet; return .accepted
    }

    private mutating func anchor(_ packet: RelayPacket, now: UInt64) {
        stableOutputs = 0
        catchUpProgress = 0
        observedArrival = nil
        packets.removeAll(keepingCapacity: true)
        previousOutput = nil
        expected = packet.sequence
        newestArrival = packet.sequence
        deadline = now + UInt64(targetPackets) * intervalNanoseconds
        packets[packet.sequence] = packet
        consecutiveConcealed = 0
        recoveryCandidate = nil
        clock.reset()
    }

    /// Add slack to future deadlines; never replay a sequence already output.
    /// Using the shifted deadline in the next observation prevents a single
    /// delayed burst from increasing the target once for every packet in it.
    private mutating func growTarget(forLateDistance distance: Int32, now: UInt64) {
        guard targetPackets < maximumTargetPackets else { return }
        let headroom = UInt64(maximumTargetPackets - targetPackets) * intervalNanoseconds
        let behind = UInt64(-Int64(distance)) * intervalNanoseconds
        let lateBy: UInt64
        if now >= deadline {
            lateBy = min(now - deadline, headroom) + min(behind, headroom)
        } else {
            guard behind > deadline - now else { return }
            lateBy = min(behind - (deadline - now), headroom)
        }
        // Two packet intervals of margin avoid chasing tiny changes in the tail.
        let extra = min(maximumTargetPackets - targetPackets,
                        Int((lateBy + intervalNanoseconds - 1) / intervalNanoseconds) + 2)
        let delay = UInt64(extra) * intervalNanoseconds
        stableOutputs = 0
        targetPackets += extra
        targetAdjustments += 1
        addedDelayNanoseconds += delay
        deadline += delay
        clock.reset()
    }

    /// A paused producer may resume behind the clock that advanced through
    /// silence. Recover only after sustained starvation and observable forward
    /// progress. A delayed burst or duplicate must not immediately rewind time.
    private mutating func recoverAfterCapturePause(_ packet: RelayPacket, now: UInt64) -> Bool {
        guard consecutiveConcealed >= starvationPackets, packets.isEmpty else { return false }
        if let lastPlayedSequence,
           Int32(bitPattern: packet.sequence &- lastPlayedSequence) <= 0 { return false }
        guard let candidate = recoveryCandidate else {
            recoveryCandidate = (packet.sequence, now, 1)
            return false
        }
        guard Int32(bitPattern: packet.sequence &- candidate.sequence) > 0 else { return false }
        let count = min(3, candidate.count + 1)
        if count >= 3, now >= candidate.startedAt,
           now - candidate.startedAt >= 2 * intervalNanoseconds {
            anchor(packet, now: now)
            return true
        }
        recoveryCandidate = (packet.sequence, candidate.startedAt, count)
        return false
    }

    /// The deadline already advanced. Preserve this slot without passing any
    /// expired PCM to the renderer or the next partial packet's edge fade.
    package mutating func silenceExpired(_ output: Output) -> Output {
        previousOutput = nil
        return Output(packet: RelayPacket(type: .audio, sequence: output.packet.sequence, payload: silence),
                      concealed: true, retainedPartialFrames: 0)
    }

    /// Live PCM only. A miss still counts as concealed, but authenticated
    /// fragments can replace part of the silence without delaying this deadline.
    package mutating func pop(now: UInt64, reassembler: RelayMediaReassembler,
                              format: RelayAudioFormat) -> Output? {
        guard let output = pop(now: now) else { return nil }
        let sequence = output.packet.sequence
        guard output.concealed else {
            previousOutput = output.packet
            return output
        }
        let previous = previousOutput?.sequence == sequence &- 1 ? previousOutput?.payload : nil
        previousOutput = nil
        guard reassembler.payloadBytes == silence.count, format.maximumPayloadBytes == silence.count,
              let fragments = reassembler.pendingFragments(sequence: sequence, now: now),
              let partial = RelayPartialPCM(format: format, fragments: fragments, previous: previous,
                                            next: packets[sequence &+ 1]?.payload) else { return output }
        var packet = RelayPacket(type: .audio, sequence: sequence, payload: partial.payload)
        packet.mediaGrantID = reassembler.pendingGrantID(sequence: sequence)
        previousOutput = packet
        // A late completion can still inform delay adaptation. Recovery must
        // never use this sequence as a new anchor after audio was delivered.
        lastPlayedSequence = sequence
        consecutiveConcealed = 0
        recoveryCandidate = nil
        return Output(packet: packet, concealed: true, retainedPartialFrames: partial.retainedFrames)
    }

    /// Require three seconds of continuous headroom. When delivery is still
    /// bursty, the falling horizon during each gap resets the observation.
    private mutating func shouldCatchUp(horizon: Int) -> Bool {
        guard reclaimDelay, targetPackets > initialTarget,
              horizon >= max(initialTarget - 2, targetPackets - 4) else {
            stableOutputs = 0
            return false
        }
        stableOutputs = min(300, stableOutputs + 1)
        guard stableOutputs == 300 else { return false }
        catchUpProgress += 1
        if catchUpProgress == RelayLiveMediaBuffering.catchUpPackets {
            targetPackets -= 1
            catchUpProgress = 0
        }
        return true
    }

    public mutating func pop(now: UInt64) -> Output? {
        guard var expected, now >= deadline else { return nil }
        if now - deadline >= 4 * intervalNanoseconds {
            clock.reset()
            // A stalled worker must not dump a large catch-up burst into playback.
            let skipped = (now - deadline) / intervalNanoseconds
            expected &+= UInt32(truncatingIfNeeded: skipped)
            stableOutputs = 0
            observedArrival = nil
            skippedDeadlines += skipped
            deadline += skipped * intervalNanoseconds
            packets = packets.filter { Int32(bitPattern: $0.key &- expected) >= 0 }
        }
        var packet = packets.removeValue(forKey: expected)
        var catchingUp = false
        if let packet {
            if correctClockDrift {
                // Sequence horizon tolerates a missing interior packet. Smooth
                // packet/timer quantization; never chase a single arrival burst.
                let horizon = packets.keys.map { Int(Int32(bitPattern: $0 &- expected)) }.max() ?? 0
                // A burst supplies many deadlines. Counting the same draining
                // batch each tick looks like a slower source and adds latency.
                // Sample once per new high sequence, hold between arrivals.
                if !reclaimDelay || newestArrival != observedArrival {
                    suppliedHorizon = horizon
                    observedArrival = newestArrival
                }
                clock.update(errorPackets: Double(suppliedHorizon - targetPackets), elapsedSeconds: 0.01)
                catchingUp = shouldCatchUp(horizon: horizon)
            }
            lastPlayedSequence = packet.sequence
            lastCompleteSequence = packet.sequence
            consecutiveConcealed = 0
            recoveryCandidate = nil
        } else {
            stableOutputs = 0
            consecutiveConcealed = min(starvationPackets, consecutiveConcealed + 1)
            if consecutiveConcealed >= 4 { clock.reset() }
        }
        self.expected = expected &+ 1
        let fraction = catchingUp ? RelayLiveMediaBuffering.catchUpStep : 0
        packet?.isCatchingUp = catchingUp
        deadline += UInt64((Double(intervalNanoseconds) * (1 - fraction) / (1 + clock.correctionPPM / 1_000_000)).rounded())
        return Output(packet: packet ?? RelayPacket(type: .audio, sequence: expected, payload: silence),
                      concealed: packet == nil, retainedPartialFrames: 0)
    }
}
