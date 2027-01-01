import Foundation
import Network
import CryptoKit
import Darwin
import RelayCore

#if DEBUG
private let traceDelivery = true
#else
private let traceDelivery = false
#endif

/// One fresh key per stream, sent only over the paired TLS control connection.
public enum RelayMediaKey {
    public static func generate() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

/// Socket state is queue-confined. A short lock protects bounded admission from
/// producer threads; neither admission nor the lock waits for network completion.
public final class RelayDatagramSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.media.send", qos: .userInitiated)
    private let admissionLock = NSLock()
    private var sendQueue = RelayMediaSendQueue()
    private var acceptsPackets = false
    private var drainScheduled = false
    private let streamID: UUID
    private let key: Data
    private let metrics: RelayMetricsCollector
    private var listener: NWListener?
    private var connection: NWConnection?
    private var ready = false
    private var stopped = false
    private let usesMediaGrants: Bool
    private var monitor: RelayMediaMonitor
    private var grants = RelayCaptureGrants()
    private var echoInFlight = false

    private let compact16: Bool
    private let channelCopy: Bool

    public init(streamID: UUID, key: Data, metrics: RelayMetricsCollector, usesMediaGrants: Bool = false,
                compact16: Bool = false, channelCopy: Bool = false) {
        self.compact16 = compact16 && usesMediaGrants
        self.channelCopy = channelCopy && compact16 && usesMediaGrants
        self.usesMediaGrants = usesMediaGrants
        #if DEBUG
        if usesMediaGrants { sendQueue.dispatchTrace = RelayPacketDispatch() }
        #endif
        self.streamID = streamID; self.key = key; self.metrics = metrics
        monitor = RelayMediaMonitor(streamID: streamID, traceDelivery: traceDelivery)
    }
    public func start(onPort: @escaping @Sendable (UInt16) -> Void,
                      onReady: @escaping @Sendable () -> Void,
                      onFailure: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            guard !stopped else { return }
            do {
                let parameters = try RelayDTLSParameters.senderParameters(preSharedKey: key, compact16: compact16)
                let listener = try NWListener(using: parameters)
                self.listener = listener
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.stopped else { return }
                    switch state {
                    case .ready: if let port = self.listener?.port { onPort(port.rawValue) }
                    case .failed(let error): onFailure(error.localizedDescription)
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    guard let self, !self.stopped, self.connection == nil else { connection.cancel(); return }
                    self.connection = connection
                    connection.stateUpdateHandler = { [weak self, weak connection] state in
                        guard let self, let connection, self.connection === connection, !self.stopped else { return }
                        switch state {
                        case .ready:
                            self.ready = true
                            if self.usesMediaGrants { self.receiveGrant(onFailure: onFailure) }
                            self.admissionLock.withLock { self.acceptsPackets = true }
                            onReady()
                        case .failed(let error): onFailure(error.localizedDescription)
                        default: break
                        }
                    }
                    connection.start(queue: self.queue)
                }
                listener.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, !self.stopped, !self.ready else { return }
                    onFailure("The encrypted audio connection did not become ready. Reconnect your iPhone.")
                }
            } catch { onFailure(error.localizedDescription) }
        }
    }
    public func noteListeningPaused(_ paused: Bool) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.monitor.listeningChanged(paused: paused)
        }
    }

    private func receiveGrant(onFailure: @escaping @Sendable (String) -> Void) {
        #if DEBUG
        let requested = DispatchTime.now().uptimeNanoseconds
        #endif
        connection?.receiveMessage { [weak self] data, _, complete, error in
            guard let self, !self.stopped else { return }
            #if DEBUG
            let callback = DispatchTime.now().uptimeNanoseconds
            var ordinary = false
            #endif
            if let data, complete {
                self.metrics.recordTransportBytesReceived(data.count)
                if let grant = RelayMediaGrant.decode(data, streamID: self.streamID) {
                    let now = DispatchTime.now().uptimeNanoseconds
                    if self.grants.receive(grant, now: now) {
                        #if DEBUG
                        ordinary = !grant.probe
                        #endif
                        self.metrics.recordMediaEvent(.mediaGrantsReceived)
                        if grant.probe { self.echoProbe(data) }
                        self.monitor.grant(grant, now: now, received: true)
                    }
                }
            }
            #if DEBUG
            self.monitor.grantReceiveCycle(requested: requested, callback: callback, ordinary: ordinary)
            #endif
            if let error { onFailure(error.localizedDescription) }
            else { self.receiveGrant(onFailure: onFailure) }
        }
    }

    // A probe has already invalidated every PCM grant. Suppress new PCM
    // while the old backlog drains. Do not build a new queue of echoes.
    private func echoProbe(_ data: Data) {
        guard let connection else { return }
        monitor.probeEcho(busy: echoInFlight)
        guard !echoInFlight else { return }
        echoInFlight = true
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            self.echoInFlight = false
            if error != nil { self.metrics.recordSendFailure() }
        })
    }

    public func send(_ packets: [RelayPacket]) {
        let admission = admissionLock.withLock { () -> (dropped: Int, schedule: Bool) in
            guard acceptsPackets else { return (0, false) }
            let dropped = sendQueue.enqueue(packets, now: DispatchTime.now().uptimeNanoseconds)
            guard !drainScheduled else { return (dropped, false) }
            drainScheduled = true
            return (dropped, true)
        }
        recordDrops(admission.dropped)
        if admission.schedule {
            // At most one scheduled ingress drain; never retain caller batches in
            // an unbounded Dispatch queue while the socket worker is stalled.
            queue.async { [self] in
                admissionLock.withLock { drainScheduled = false }
                drainPending()
            }
        }
    }

    private func drainPending() {
        guard !stopped, ready, let connection else { return }
        while true {
            let next = admissionLock.withLock {
                let expired = sendQueue.discardExpired(now: DispatchTime.now().uptimeNanoseconds)
                return (expired, sendQueue.nextTimedSubmission())
            }
            recordDrops(next.0)
            guard let submission = next.1 else { return }
            let packet = submission.packet
            let dequeued = DispatchTime.now().uptimeNanoseconds
            var grantID: UInt64?
            if usesMediaGrants {
                switch grants.decision(capturedAt: packet.capturedAt, now: dequeued) {
                case .success(let id): grantID = id
                case .failure(let reason):
                    monitor.rejected(reason, sequence: packet.sequence, grantID: grants.lastReceivedID)
                    admissionLock.withLock {
                        #if DEBUG
                        sendQueue.dispatchTrace?.record(packet.sequence, reason.dispatchState)
                        #endif
                        sendQueue.complete(submission.token)
                    }
                    monitor.dequeued(enqueuedAt: submission.enqueuedAt, capturedAt: packet.capturedAt, now: dequeued)
                    metrics.recordMediaEvent(.senderWithoutFreshGrant)
                    recordDrops(1)
                    continue
                }
            }
            let datagrams = RelayMediaDatagram.encode(packet: packet, streamID: streamID, grantID: grantID,
                                                      compact16: compact16, channelCopy: channelCopy)
            guard !datagrams.isEmpty else {
                admissionLock.withLock {
                    #if DEBUG
                    sendQueue.dispatchTrace?.record(packet.sequence, .encodingFailed)
                    #endif
                    sendQueue.complete(submission.token)
                }
                metrics.recordMediaEvent(.invalidMediaPayload)
                recordDrops(1)
                continue
            }
            let completion = SendCompletion(remaining: datagrams.count)
            let bytes = datagrams.reduce(0) { $0 + $1.count }
            if channelCopy {
                if datagrams.count == 2 { metrics.recordMediaEvent(.distinctStereoPackets) }
                else { metrics.recordMediaEvent(bytes == 42 ? .copiedSilentPackets : .copiedChannelPackets) }
            }
            let submitted = DispatchTime.now().uptimeNanoseconds
            for index in datagrams.indices {
                let data = datagrams[index]
                #if DEBUG
                monitor.traceFragment(sequence: packet.sequence, index: index, count: datagrams.count,
                                      now: index == 0 ? submitted : DispatchTime.now().uptimeNanoseconds)
                #endif
                connection.send(content: data, completion: .contentProcessed { [weak self] error in
                    guard let self, !self.stopped else { return }
                    completion.remaining -= 1
                    completion.failed = completion.failed || error != nil
                    if completion.remaining == 0 {
                        self.monitor.completed(sequence: packet.sequence, submittedAt: submitted,
                                               now: DispatchTime.now().uptimeNanoseconds)
                        self.admissionLock.withLock {
                            #if DEBUG
                            self.sendQueue.dispatchTrace?.record(packet.sequence, completion.failed ? .sendFailed : .completed)
                            #endif
                            self.sendQueue.complete(submission.token)
                        }
                        if completion.failed { self.metrics.recordSendFailure() }
                        else { self.metrics.recordSendCompleted(type: .audio, payloadBytes: packet.payload.count,
                            encodedPacketBytes: bytes, framedBytes: bytes) }
                        self.drainPending()
                    }
                })
            }
            monitor.submitted(sequence: packet.sequence, grantID: grantID, now: submitted)
            monitor.dequeued(enqueuedAt: submission.enqueuedAt, capturedAt: packet.capturedAt, now: dequeued)
        }
    }

    private func recordDrops(_ count: Int) {
        if count > 0 {
            metrics.recordMediaEvent(.senderDroppedPackets, count: UInt64(count))
        }
    }
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            stopped = true; ready = false
            publishSender()
            admissionLock.withLock {
                acceptsPackets = false
                sendQueue.reset()
            }
            connection?.cancel(); connection = nil
            listener?.cancel(); listener = nil
        }
    }
    /// For a manual export during an active stream. Stop publishes automatically.
    public func publishDiagnostics() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync { publishSender() }
    }

    private func publishSender() {
        #if DEBUG
        var report = monitor.report
        report.packetDispatch = admissionLock.withLock { sendQueue.dispatchTrace }
        metrics.publishMediaStream(report)
        #else
        metrics.publishMediaStream(monitor.report)
        #endif
    }

    private final class SendCompletion: @unchecked Sendable {
        var remaining: Int; var failed = false
        init(remaining: Int) { self.remaining = remaining }
    }
}

public final class RelayDatagramReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "relay.media.receive", qos: .userInitiated)
    private let connection: NWConnection
    private let metrics: RelayMetricsCollector
    private var reassembler: RelayMediaReassembler
    private let format: RelayAudioFormat
    private var playout: RelayDeadlinePlayout
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var lastArrival: UInt64?
    private var lastIPArrival: UInt64?
    private var lastCallbackArrival: UInt64?
    private var expired: UInt64 = 0
    private var skipped: UInt64 = 0
    private var ready = false
    private var playoutEnabled = true
    private var monitor: RelayMediaMonitor
    private var diagnostics: RelayPlayoutDiagnostics
    public let playbackPriority: RelayPlaybackPriority
    private let usesMediaGrants: Bool
    private var freshness: RelayMediaFreshness
    private var grantInFlight = false
    private let compact16: Bool
    private let channelCopy: Bool
    private let earlyReceive: Bool
    #if DEBUG
    private var lastActiveCallback: UInt64?
    private var packets: RelayPacketRecorder?
    #endif

    public convenience init(host: NWEndpoint.Host, port: UInt16, key: Data, streamID: UUID,
                format: RelayAudioFormat, metrics: RelayMetricsCollector, usesMediaGrants: Bool = false,
                priority: RelayPlaybackPriority = .continuity, compact16: Bool = false,
                channelCopy: Bool = false) throws {
        try self.init(host: host, port: port, key: key, streamID: streamID, format: format,
                      metrics: metrics, usesMediaGrants: usesMediaGrants, priority: priority,
                      compact16: compact16, channelCopy: channelCopy, arguments: ProcessInfo.processInfo.arguments)
    }

    init(host: NWEndpoint.Host, port: UInt16, key: Data, streamID: UUID, format: RelayAudioFormat,
         metrics: RelayMetricsCollector, usesMediaGrants: Bool, priority: RelayPlaybackPriority,
         compact16: Bool, channelCopy: Bool, arguments: [String]) throws {
        #if DEBUG
        if usesMediaGrants && priority == .video { packets = RelayPacketRecorder() }
        earlyReceive = usesMediaGrants && priority == .video && compact16 && !channelCopy
            && arguments.contains("--relay-test-early-receive")
        #else
        earlyReceive = false
        #endif
        guard !channelCopy || compact16, !compact16 || (usesMediaGrants && RelayCompactPCM.supports(format)) else {
            throw MediaError.invalidFormat
        }
        self.compact16 = compact16
        self.channelCopy = channelCopy
        playbackPriority = priority.resolved(usesMediaGrants: usesMediaGrants)
        monitor = RelayMediaMonitor(streamID: streamID, traceDelivery: traceDelivery)
        diagnostics = RelayPlayoutDiagnostics(priority: playbackPriority)
        freshness = RelayMediaFreshness(priority: playbackPriority)
        self.usesMediaGrants = usesMediaGrants
        guard format.isValidForRelayV1 else { throw MediaError.invalidFormat }
        guard let port = NWEndpoint.Port(rawValue: port) else { throw MediaError.invalidPort }
        connection = NWConnection(host: host, port: port, using: try RelayDTLSParameters.make(preSharedKey: key))
        self.metrics = metrics
        self.format = format
        reassembler = RelayLiveMediaBuffering.makeReassembler(streamID: streamID, payloadBytes: format.maximumPayloadBytes)
        playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: format.maximumPayloadBytes, reclaimDelay: usesMediaGrants,
                                                     priority: playbackPriority)
    }
    public func start(onReady: @escaping @Sendable () -> Void,
                      onPacket: @escaping @Sendable (RelayPacket) -> Void,
                      onDiscontinuity: @escaping @Sendable () -> Void = {},
                      onFailure: @escaping @Sendable (String) -> Void) {
        start(onReady: onReady, onOutput: { onPacket($0.packet) }, onRepair: { _, _ in },
              onDiscontinuity: onDiscontinuity, onFailure: onFailure)
    }

    /// Only onOutput advances the audio timeline. A repair may fill a matching
    /// unread slot before its local grant expiry, never append another packet.
    public func start(onReady: @escaping @Sendable () -> Void,
                      onOutput: @escaping @Sendable (RelayDeadlinePlayout.Output) -> Void,
                      onRepair: @escaping @Sendable (RelayPacket, UInt64) -> Void,
                      onDiscontinuity: @escaping @Sendable () -> Void = {},
                      onFailure: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            guard !stopped else { return }
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    self.ready = true
                    self.receive(onRepair: onRepair, onFailure: onFailure)
                    let timer = DispatchSource.makeTimerSource(queue: self.queue)
                    timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
                    timer.setEventHandler { [weak self] in
                        self?.tick(onOutput: onOutput, onDiscontinuity: onDiscontinuity)
                    }
                    self.timer = timer; timer.resume()
                    onReady()
                case .failed(let error): onFailure(error.localizedDescription)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, !self.stopped, !self.ready else { return }
                onFailure("The encrypted audio connection timed out. Reconnect to your Mac.")
            }
        }
    }
    private func receive(onRepair: @escaping @Sendable (RelayPacket, UInt64) -> Void,
                         onFailure: @escaping @Sendable (String) -> Void) {
        #if DEBUG
        let requested = DispatchTime.now().uptimeNanoseconds
        #endif
        connection.receiveMessage { [weak self] data, context, complete, error in
            guard let self, !self.stopped else { return }
            #if DEBUG
            let callback = DispatchTime.now().uptimeNanoseconds
            let previous = self.lastActiveCallback
            self.lastActiveCallback = nil
            #endif
            // One outstanding receive in either mode. The next callback uses
            // this same serial queue and cannot overtake the current decode.
            if self.earlyReceive && error == nil {
                self.receive(onRepair: onRepair, onFailure: onFailure)
            }
            if let data, complete, self.usesMediaGrants,
               let echo = RelayMediaGrant.decode(data, streamID: self.reassembler.streamID), echo.probe {
                self.metrics.recordTransportBytesReceived(data.count)
                if self.playoutEnabled {
                    let now = DispatchTime.now().uptimeNanoseconds
                    let result = self.freshness.evaluateEcho(echo, now: now)
                    self.monitor.echo(result, grantID: echo.id, now: now)
                    if case .accepted = result {
                        self.metrics.recordMediaEvent(.backlogProbeReplies)
                        if self.freshness.usedEarlyVideoRecovery { self.metrics.recordMediaEvent(.earlyVideoProbeReplies) }
                    }
                }
            } else if let data, complete {
                // Network's IP timestamps use MONOTONIC_RAW, not DispatchTime's
                // uptime clock. Never subtract timestamps from different clocks.
                let rawNow = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
                if let last = self.lastCallbackArrival, rawNow >= last {
                    self.metrics.recordTiming(.mediaDatagramCallbackInterval, nanoseconds: rawNow - last)
                }
                self.lastCallbackArrival = rawNow
                if let ip = context?.protocolMetadata(definition: NWProtocolIP.definition) as? NWProtocolIP.Metadata,
                   ip.receiveTime > 0, rawNow >= ip.receiveTime {
                    let receivedAt = ip.receiveTime
                    self.metrics.recordMediaEvent(.timestampedDatagrams)
                    self.metrics.recordTiming(.mediaIPToCallback, nanoseconds: rawNow - receivedAt)
                    if let last = self.lastIPArrival, receivedAt >= last {
                        self.metrics.recordTiming(.mediaIPArrivalInterval, nanoseconds: receivedAt - last)
                    }
                    self.lastIPArrival = receivedAt
                } else { self.metrics.recordMediaEvent(.datagramsWithoutReceiveTimestamp) }
                self.metrics.recordMediaEvent(.datagramsReceived)
                self.metrics.recordTransportBytesReceived(data.count)
                let now = DispatchTime.now().uptimeNanoseconds
                if let fragment = RelayMediaDatagram.decode(data, compact16: self.compact16, channelCopy: self.channelCopy), fragment.streamID == self.reassembler.streamID,
                   fragment.totalBytes == self.reassembler.payloadBytes,
                   self.usesMediaGrants == (fragment.grantID != nil) {
                    if self.playoutEnabled && !self.freshness.probing {
                        #if DEBUG
                        self.monitor.receiveCycle(previous: previous, requested: requested, callback: callback)
                        self.lastActiveCallback = callback
                        self.monitor.traceFragment(sequence: fragment.sequence, index: fragment.index,
                                                   count: fragment.fragmentCount, now: callback)
                        #endif
                        self.monitor.fragment(sequence: fragment.sequence, grantID: fragment.grantID, now: now)
                    }
                    let age = self.freshness.age(of: fragment.grantID, now: now)
                    #if DEBUG
                    if self.playoutEnabled {
                        self.packets?.fragment(fragment.sequence, index: fragment.index, count: fragment.fragmentCount,
                            grant: fragment.grantID, eligible: age != nil, probing: self.freshness.probing, now: callback)
                    }
                    if self.playoutEnabled && self.usesMediaGrants && !self.freshness.probing {
                        self.monitor.checkedFragment(eligible: age != nil, now: now)
                    }
                    #endif
                    if self.usesMediaGrants && age == nil {
                        if self.playoutEnabled { self.freshness.rejectedFragment(now: now) }
                        self.metrics.recordMediaEvent(.staleMediaFragments)
                    } else if let packet = self.reassembler.accept(fragment, now: now) {
                        if let age {
                            self.freshness.assembled(now: now, grantAge: age)
                            self.monitor.assembled(sequence: packet.sequence, now: now)
                            self.metrics.recordTiming(.grantAgeAtAssembly, nanoseconds: age)
                        }
                        self.metrics.recordPacketDecoded(type: .audio, payloadBytes: packet.payload.count)
                        if let last = self.lastArrival {
                            self.metrics.recordPlaybackArrivalInterval(nanoseconds: now - last, jitterEstimateNanoseconds: 0)
                            self.metrics.recordTiming(.mediaPacketArrivalInterval, nanoseconds: now - last)
                        }
                        self.lastArrival = now
                        if self.playoutEnabled {
                            let adjustments = self.playout.targetAdjustments
                            let addedDelay = self.playout.addedDelayNanoseconds
                            let admission = self.playout.insert(packet, now: now)
                            #if DEBUG
                            self.packets?.assembled(packet.sequence, admission: admission, now: now)
                            #endif
                            switch admission {
                            case .late:
                                #if DEBUG
                                self.monitor.lateDuringReturn()
                                #endif
                                self.metrics.recordMediaEvent(.latePackets)
                                // The same V2 grant checked at assembly bounds the
                                // handoff to the playback worker. Never mint a new one.
                                if self.playbackPriority == .video, let age {
                                    let expiry = now + (RelayMediaFreshness.limit - age)
                                    onRepair(packet, expiry)
                                }
                            case .duplicate: self.metrics.recordMediaEvent(.duplicatePackets)
                            case .resynchronized: self.metrics.recordMediaEvent(.resynchronizations)
                            case .accepted: break
                            }
                            self.diagnostics.arrival(now: now, targetPackets: self.playout.targetPackets)
                            if self.playout.targetAdjustments > adjustments {
                                self.metrics.recordMediaEvent(.playoutTargetAdjustments,
                                    count: self.playout.targetAdjustments - adjustments)
                                self.metrics.recordMediaEvent(.playoutAddedDelayPackets,
                                    count: (self.playout.addedDelayNanoseconds - addedDelay) / self.playout.intervalNanoseconds)
                            }
                        } else {
                            self.metrics.recordMediaEvent(.intentionallyPausedPackets)
                        }
                    }
                } else { self.metrics.recordMediaEvent(.invalidDatagrams) }
            }
            if let error { onFailure(error.localizedDescription) }
            else if !self.earlyReceive { self.receive(onRepair: onRepair, onFailure: onFailure) }
        }
    }
    private func sendGrantIfDue(now: UInt64) {
        guard !grantInFlight, let grant = freshness.issueIfDue(now: now) else { return }
        grantInFlight = true
        if grant.probe { metrics.recordMediaEvent(.backlogProbesSent) }
        if freshness.accelerating(now: now) { metrics.recordMediaEvent(.acceleratedMediaGrants) }
        connection.send(content: grant.encode(streamID: reassembler.streamID),
                        completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            self.grantInFlight = false
            self.monitor.grantCompleted(issued: now, now: DispatchTime.now().uptimeNanoseconds)
            if error != nil { self.metrics.recordMediaEvent(.mediaGrantSendFailures) }
        })
        monitor.grant(grant, now: now, received: false)
    }

    private func tick(onOutput: @Sendable (RelayDeadlinePlayout.Output) -> Void,
                      onDiscontinuity: @Sendable () -> Void) {
        guard !stopped else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        reassembler.expire(now: now)
        if reassembler.expiredPackets > expired {
            metrics.recordMediaEvent(.expiredReassemblies, count: reassembler.expiredPackets - expired)
            expired = reassembler.expiredPackets
        }
        guard playoutEnabled else { return }
        monitor.tick(now: now)
        if usesMediaGrants {
            let rescuing = freshness.rescuing
            if let cause = freshness.startRecovery(now: now) {
                if rescuing { metrics.recordMediaEvent(.expiryRescueEscalations) }
                monitor.startedRecovery(cause, now: now)
                metrics.recordMediaEvent(.backlogRecoveries)
                resetTimeline()
                onDiscontinuity()
            } else if !rescuing, freshness.rescuing {
                metrics.recordMediaEvent(.expiryRescueAttempts)
            }
            sendGrantIfDue(now: now)
            guard !freshness.probing else { return }
        }
        for _ in 0..<4 {
            #if DEBUG
            let previousSkips = playout.skippedDeadlines
            var expiredOutput = false
            #endif
            guard var output = playout.pop(now: now, reassembler: reassembler, format: format) else { break }
            if usesMediaGrants, !output.concealed || output.retainedPartialFrames > 0 {
                let handoff = DispatchTime.now().uptimeNanoseconds
                let rescuing = freshness.rescuing
                if let age = freshness.checkOutput(id: output.packet.mediaGrantID, now: handoff) {
                    if rescuing { metrics.recordMediaEvent(.expiryRescueFreshOutputs) }
                    monitor.freshOutput(sequence: output.packet.sequence, grantID: output.packet.mediaGrantID, now: handoff)
                    metrics.recordTiming(.grantAgeAtPlayout, nanoseconds: age)
                    if let assembled = output.packet.assembledAt, assembled <= handoff {
                        metrics.recordTiming(.assemblyToPlayout, nanoseconds: handoff - assembled)
                    }
                } else {
                    metrics.recordMediaEvent(.staleMediaOutputs)
                    guard playbackPriority == .video else { continue }
                    #if DEBUG
                    expiredOutput = true
                    #endif
                    output = playout.silenceExpired(output)
                }
            }
            #if DEBUG
            packets?.output(output.packet.sequence, concealed: output.concealed, retained: output.retainedPartialFrames,
                expired: expiredOutput, window: monitor.packetWindow, skipped: playout.skippedDeadlines - previousSkips,
                now: output.concealed || previousSkips != playout.skippedDeadlines ? DispatchTime.now().uptimeNanoseconds : now)
            #endif
            monitor.output(sequence: output.packet.sequence,
                           empty: output.concealed && output.retainedPartialFrames == 0)
            diagnostics.output(now: now, sequence: output.packet.sequence,
                               concealed: output.concealed, targetPackets: playout.targetPackets,
                               retainedPartialFrames: output.retainedPartialFrames)
            if output.concealed { metrics.recordMediaEvent(.concealedPackets) }
            if output.packet.isCatchingUp { metrics.recordMediaEvent(.catchUpPackets) }
            onOutput(output)
        }
        if playout.skippedDeadlines > skipped {
            metrics.recordMediaEvent(.skippedDeadlines, count: playout.skippedDeadlines - skipped)
            skipped = playout.skippedDeadlines
        }
    }
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            stopped = true
            monitor.interruptRecovery(now: DispatchTime.now().uptimeNanoseconds)
            publishReceiver()
            timer?.cancel(); timer = nil
            connection.cancel()
        }
    }
    /// Keep authenticated transport alive while discarding paused audio. Resume
    /// starts a fresh deadline timeline, never a backlog accumulated during a call.
    public func setPlayoutEnabled(_ enabled: Bool) {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            guard !stopped, playoutEnabled != enabled else { return }
            playoutEnabled = enabled
            monitor.interruptRecovery(now: DispatchTime.now().uptimeNanoseconds)
            freshness.invalidate()
            diagnostics.endInterval()
            resetTimeline()
        }
    }

    private func resetTimeline() {
        #if DEBUG
        lastActiveCallback = nil
        #endif
        monitor.endInterval()
        diagnostics.endRun()
        reassembler = RelayLiveMediaBuffering.makeReassembler(streamID: reassembler.streamID, payloadBytes: reassembler.payloadBytes)
        playout = RelayLiveMediaBuffering.makePlayout(payloadBytes: reassembler.payloadBytes, reclaimDelay: usesMediaGrants,
                                                     priority: playbackPriority)
        expired = 0
        skipped = 0
        lastArrival = nil
    }
    private func publishReceiver() {
        #if DEBUG
        var report = monitor.report
        report.packetReception = packets?.snapshot(stopped: stopped)
        metrics.publishMediaStream(report)
        #else
        metrics.publishMediaStream(monitor.report)
        #endif
    }

    public func diagnosticContext() -> [String: String] {
        dispatchPrecondition(condition: .notOnQueue(queue))
        return queue.sync {
            publishReceiver()
            return diagnostics.context.merging(["playbackPriority": playbackPriority.rawValue,
             "deadlineInitialTargetMilliseconds": String(playbackPriority.initialPackets * 10),
             "mediaReceiveOrder": earlyReceive ? "beforeProcessing" : "afterProcessing",
             "mediaWirePCM": compact16 ? "s16le" : "f32le",
             "channelCopy": channelCopy ? "enabled" : "disabled",
             "mediaGrantCadence": playbackPriority == .video ? "adaptive-50-25ms" : (usesMediaGrants ? "50ms" : "n/a"),
             "mediaFreshness": usesMediaGrants ? "v2 receiver grants" : "v1 unmeasured",
             "mediaGrantLimitMilliseconds": usesMediaGrants ? String(RelayMediaFreshness.limit / 1_000_000) : "n/a",
             "deadlineTargetMilliseconds": String(playout.targetPackets * 10),
             "deadlineMaximumTargetMilliseconds": String(playbackPriority.maximumPackets * 10),
             "deadlineCapacityPackets": String(playout.capacity),
             "reassemblyLifetimeMilliseconds": String(reassembler.lifetimeNanoseconds / 1_000_000),
             "deadlineClockCorrectionPPM": String(playout.clockCorrectionPPM),
             "clockDiscipline": "occupancy feedback / ±2000 ppm / 250 ppm per second"]) { _, new in new }
        }
    }
    private enum MediaError: Error { case invalidPort, invalidFormat }
}
