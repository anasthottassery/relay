import Foundation

/// One endpoint of one negotiated media stream. Only IDs already on the wire
/// correlate peers. Elapsed times are differences on a single local clock.
public struct RelayMediaStreamReport: Codable, Equatable, Sendable {
    public struct Incident: Codable, Equatable, Sendable {
        public let kind: String
        public let sequence: UInt32?
        public let grantID: UInt64?
        public let durationNS: UInt64?
        public let longestTickGapNS: UInt64?
    }

    public let streamID: UUID
    public fileprivate(set) var timings: [String: RelayTimingSummary] = [:]
    public fileprivate(set) var counts: [String: UInt64] = [:]
    public fileprivate(set) var incidents: [Incident] = []
    public fileprivate(set) var omittedIncidents: UInt64 = 0
    public fileprivate(set) var deliveryTrace: RelayDeliveryTrace?
    public package(set) var packetDispatch: RelayPacketDispatch?
    public package(set) var packetReception: RelayPacketReception?
    public package(set) var packetRender: RelayPacketRender?
    public package(set) var audioSessions: RelayAudioSessionHistory?
}

/// Owned by the existing serial media worker. No additional timer, dispatch
/// per packet, cross-device clock comparison or callback into application code.
package struct RelayMediaMonitor: Sendable {
    package private(set) var report: RelayMediaStreamReport
    private var lastSubmission: UInt64?
    private var lastTick: UInt64?
    private var lastFragment: UInt64?
    private var longestTickGap: UInt64 = 0
    private var previousMiss: UInt32?
    private var consecutiveMisses = 0
    static let incidentLimit = 128
    static let longGap: UInt64 = 100_000_000

    private var origin: UInt64?
    private var interval: UInt64 = 0

    package init(streamID: UUID, traceDelivery: Bool = false) {
        report = RelayMediaStreamReport(streamID: streamID)
        report.incidents.reserveCapacity(Self.incidentLimit)
        if traceDelivery { report.deliveryTrace = RelayDeliveryTrace() }
    }

    package mutating func traceFragment(sequence: UInt32, index: Int, count: Int, now: UInt64) {
        guard !listeningPaused else { return }
        trace(id: UInt64(sequence), index: index, count: count, now: now)
    }

    private mutating func trace(id: UInt64, index: Int, count: Int, now: UInt64) {
        guard report.deliveryTrace?.truncated == false else { return }
        if origin == nil { origin = now }
        guard let origin else { return }
        report.deliveryTrace?.append(elapsed: now >= origin ? now - origin : .max,
                                     id: id, interval: interval, index: index, count: count)
    }

    // Only fixed field names enter these dictionaries. Never key by packet ID.
    mutating func record(_ field: String, _ duration: UInt64) {
        report.timings[field, default: RelayTimingSummary()].record(nanoseconds: duration)
    }

    mutating func count(_ field: String) {
        report.counts[field, default: 0] += 1
    }

    mutating func incident(_ kind: String, sequence: UInt32? = nil, grantID: UInt64? = nil,
                           duration: UInt64? = nil, tickGap: UInt64? = nil) {
        count(kind)
        guard report.incidents.count < Self.incidentLimit else {
            report.omittedIncidents += 1
            return
        }
        report.incidents.append(.init(kind: kind, sequence: sequence, grantID: grantID,
                                      durationNS: duration, longestTickGapNS: tickGap))
    }

    private struct Recovery: Sendable {
        let start: UInt64
        var echo: UInt64?
        var assembled = false
    }

    #if DEBUG
    var returnWindow: ReturnWindow?
    #endif
    private var recovery: Recovery?
    private var lastComplete: UInt32?

    package mutating func startedRecovery(_ cause: RelayMediaFreshness.RecoveryCause, now: UInt64) {
        #if DEBUG
        abandonReturn(.probe)
        #endif
        interruptRecovery(now: now)
        incident(cause.rawValue, sequence: lastComplete)
        recovery = Recovery(start: now)
    }

    package mutating func probeEcho(busy: Bool) {
        count(busy ? "echoBusy" : "echoSubmitted")
    }

    package mutating func echo(_ result: RelayMediaFreshness.EchoResult, grantID: UInt64, now: UInt64) {
        switch result {
        case .unmatched:
            count("unmatchedEcho")
        case .slow(let age):
            record("slowEchoAge", age)
        case .accepted(let age):
            guard let start = recovery?.start, now >= start else { return }
            #if DEBUG
            beginEchoReturn(now: now)
            #endif
            recovery?.echo = now
            record("acceptedEchoAge", age)
            record("probing", now - start)
            incident("echoAccepted", grantID: grantID, duration: now - start)
        }
    }

    package mutating func assembled(sequence: UInt32, now: UInt64) {
        #if DEBUG
        observeAssembly(now: now)
        #endif
        lastComplete = sequence
        guard let current = recovery, !current.assembled,
              let echo = current.echo, now >= echo else { return }
        record("echoToAssembly", now - echo)
        recovery?.assembled = true
    }

    // Called only for a nonempty, still-fresh output. Silence, expired
    // output and late repair must not complete the measured recovery.
    package mutating func freshOutput(sequence: UInt32, grantID: UInt64?, now: UInt64) {
        #if DEBUG
        finishReturn(now: now)
        #endif
        guard let current = recovery, let echo = current.echo, now >= echo else { return }
        record("echoToFreshOutput", now - echo)
        record("recoveryToFreshOutput", now - current.start)
        incident("freshOutput", sequence: sequence, grantID: grantID, duration: now - current.start)
        recovery = nil
    }

    package mutating func interruptRecovery(now: UInt64) {
        #if DEBUG
        abandonReturn(.reset)
        #endif
        guard let current = recovery else { return }
        recovery = nil
        count(current.echo == nil ? "endedWhileProbing" : "endedBeforeFreshOutput")
        if now >= current.start { record("unfinishedRecovery", now - current.start) }
    }

    #if DEBUG
    private var previousGrantCallback: UInt64?

    // Only compare consecutive callbacks that both accepted ordinary grants.
    // The pending span includes the OS stack and queue scheduling.
    package mutating func grantReceiveCycle(requested: UInt64, callback: UInt64, ordinary: Bool) {
        guard ordinary, !listeningPaused, requested <= callback else {
            previousGrantCallback = nil
            return
        }
        defer { previousGrantCallback = callback }
        guard let previousGrantCallback, previousGrantCallback <= requested else { return }
        record("grantCallbackToRequest", requested - previousGrantCallback)
        record("grantRequestToCallback", callback - requested)
    }
    #endif

    private var previousOrdinary: (id: UInt64, time: UInt64)?
    private var lastRejection: RelayCaptureGrants.Rejection?
    private var listeningPaused = false

    /// Only a status observation on the sender. Never gates audio or grants.
    package mutating func listeningChanged(paused: Bool) {
        guard paused != listeningPaused else { return }
        listeningPaused = paused
        endInterval()
    }

    package mutating func grant(_ grant: RelayMediaGrant, now: UInt64, received: Bool) {
        guard !grant.probe, !listeningPaused else {
            if grant.probe && previousOrdinary != nil { interval &+= 1 }
            previousOrdinary = nil
            return
        }
        #if DEBUG
        if !received { renewalIssued(now: now) }
        #endif
        trace(id: grant.id, index: 0, count: 0, now: now)
        if let last = previousOrdinary, now >= last.time, grant.id > last.id {
            let interval = now - last.time
            record(received ? "grantArrivalInterval" : "grantIssueInterval", interval)
            if received && grant.id - last.id > 1 { count("grantIDJumps") }
            if interval > Self.longGap {
                incident(received ? "grantArrivalGap" : "grantIssueGap", grantID: grant.id, duration: interval)
            }
        }
        previousOrdinary = (grant.id, now)
    }

    package mutating func grantCompleted(issued: UInt64, now: UInt64) {
        if now >= issued { record("grantLocalCompletion", now - issued) }
    }

    package mutating func rejected(_ reason: RelayCaptureGrants.Rejection, sequence: UInt32, grantID: UInt64?) {
        count(reason.rawValue)
        if listeningPaused { count("rejectedWhilePaused") }
        if reason != lastRejection {
            incident("start." + reason.rawValue, sequence: sequence, grantID: grantID)
        }
        lastRejection = reason
    }

    package mutating func dequeued(enqueuedAt: UInt64, capturedAt: UInt64?, now: UInt64) {
        if now >= enqueuedAt { record("queueWait", now - enqueuedAt) }
        if let capturedAt, now >= capturedAt { record("captureToDequeue", now - capturedAt) }
    }

    package mutating func submitted(sequence: UInt32, grantID: UInt64?, now: UInt64) {
        if lastRejection != nil {
            incident("firstSubmissionAfterRejection", sequence: sequence, grantID: grantID)
            lastRejection = nil
        }
        if let lastSubmission, now >= lastSubmission {
            let elapsed = now - lastSubmission
            record("submissionInterval", elapsed)
            if elapsed > Self.longGap {
                incident("submissionGap", sequence: sequence, grantID: grantID, duration: elapsed)
            }
        }
        lastSubmission = now
    }

    package mutating func completed(sequence: UInt32, submittedAt: UInt64, now: UInt64) {
        guard now >= submittedAt else { return }
        let elapsed = now - submittedAt
        record("localSendCompletion", elapsed)
        if elapsed > Self.longGap { incident("slowCompletion", sequence: sequence, duration: elapsed) }
    }

    // Boundaries from the same callback queue. The second span can include
    // queueing and earlier work even when a receive has already been posted.
    package mutating func receiveCycle(previous: UInt64?, requested: UInt64, callback: UInt64) {
        guard let previous, previous <= requested, requested <= callback else { return }
        record("callbackToRequest", requested - previous)
        record("requestToCallback", callback - requested)
        if callback - previous > Self.longGap {
            record("gapCallbackToRequest", requested - previous)
            record("gapRequestToCallback", callback - requested)
        }
    }

    package mutating func tick(now: UInt64) {
        if let lastTick, now >= lastTick {
            record("receiverTickInterval", now - lastTick)
        }
        if let lastFragment, now >= lastFragment {
            let boundary = min(now, max(lastTick ?? lastFragment, lastFragment))
            longestTickGap = max(longestTickGap, now - boundary)
        }
        lastTick = now
    }

    package mutating func fragment(sequence: UInt32, grantID: UInt64?, now: UInt64) {
        defer { lastFragment = now; longestTickGap = 0 }
        guard let lastFragment, now >= lastFragment, now - lastFragment > Self.longGap else { return }
        let elapsed = now - lastFragment
        // Include the open tail. Without this, a callback running immediately
        // before a delayed timer would hide the stall. No tick means a full gap.
        let boundary = min(now, max(lastTick ?? lastFragment, lastFragment))
        let gap = min(elapsed, max(longestTickGap, now - boundary))
        #if DEBUG
        if grantID != nil { beginGapReturn(now: now) }
        #endif
        record("longGapWithoutTick", gap)
        incident("fragmentGap", sequence: sequence, grantID: grantID, duration: elapsed, tickGap: gap)
    }

    package mutating func output(sequence: UInt32, empty: Bool) {
        if !empty { previousMiss = nil; consecutiveMisses = 0; return }
        #if DEBUG
        emptyDuringReturn()
        #endif
        let follows = previousMiss.map { $0 &+ 1 == sequence } ?? false
        consecutiveMisses = follows ? min(7, consecutiveMisses + 1) : 1
        previousMiss = sequence
        if consecutiveMisses == 6 { incident("emptyRun", sequence: sequence &- 5) }
    }

    /// Do not bridge an intentional pause or a reset with a synthetic gap.
    package mutating func endInterval() {
        #if DEBUG
        previousGrantCallback = nil
        abandonReturn(.reset)
        #endif
        interval &+= 1
        lastComplete = nil
        previousOrdinary = nil
        lastRejection = nil
        lastSubmission = nil
        lastTick = nil
        lastFragment = nil
        longestTickGap = 0
        consecutiveMisses = 0
        previousMiss = nil
    }
}
