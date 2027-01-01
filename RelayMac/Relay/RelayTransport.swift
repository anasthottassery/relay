import Foundation
import Network
import OSLog
import RelayCore
import RelaySecurity

final class RelayTransport {

    private var listener: NWListener?
    private var listenerAwaitingRotation: NWListener?
    private var connection: NWConnection?
    private var streamDecoder = RelayStreamDecoder()
    private var nextControlSequence: UInt32 = 0
    private var activeSessionID: UUID?
    private var peerAudioFormats: [RelayAudioFormat] = []
    private var peerSupportsMediaGrants = false
    private var peerPrefersCompactPCM = false
    private var peerSupportsChannelCopy = false
    private var usedCompactPCM = false
    private var activeAudioFormat: RelayAudioFormat?
    private var lastNegotiatedAudioFormat: RelayAudioFormat?
    private var activeAudioStreamRequestID: UUID?
    private var lastMacSendAudioFormat: RelayAudioFormat?
    private var pendingMacStreamRequestID: UUID?
    private var pendingMacStreamFormat: RelayAudioFormat?
    private var pendingMacStreamCompletion: ((Result<RelayAudioFormat, Error>) -> Void)?
    private var activeMacStreamRequestID: UUID?
    private var activeMacStreamFormat: RelayAudioFormat?
    private var macTestFileSource: RelayMacTestFileSource?
    private var systemAudioSource: RelaySystemAudioSource?
    private var mediaSender: RelayDatagramSender?
    private let playbackController = RelayMacPlaybackController()
    var onRemotePlaybackStatus: ((String?) -> Void)?
    var onRemoteListeningState: ((Bool) -> Void)?
    var onStartSharingRequest: ((@escaping (String?) -> Void) -> Void)?
    private var remoteSharingRequestID: UUID?
    private var remoteSharingResponse: RelayControlMessage?

    /// Requests a receiver-side pause without ending the stream or restoring Mac output.
    /// The iPhone returns its actual state through the existing listeningState message.
    func requestListeningPaused(_ paused: Bool) -> Bool {
        guard activeSessionID != nil, let connection, let streamID = activeMacStreamRequestID,
              mediaSender != nil else { return false }
        sendControlMessage(RelayControlMessage(kind: .listeningState, requestID: streamID,
            deviceName: "RelayMac", playbackPaused: paused), over: connection)
        return true
    }
    private var mediaReady = false
    private var pendingMediaStart: (() -> Void)?
    private var usedDatagramMedia = false
    private var useSystemAudio = false
    private var audioSendQueue = RelayAudioSendQueue()
    private var onAudioQueueDrained: (() -> Void)?
    private var audioSendQueueHighWaterPackets = 0
    private var audioSendQueueOverflowCount = 0
    private var maximumAudioSendCompletionNanoseconds: UInt64 = 0
    private let logger = Logger(subsystem: "mdat.Relay", category: "Transport")
    private var transferReport: NWConnection.PendingDataTransferReport?
    var onSharingError: ((String) -> Void)?

    func startSystemAudio(completion: @escaping (Result<RelayAudioFormat, Error>) -> Void) {
        guard pendingMacStreamRequestID == nil, activeMacStreamRequestID == nil else {
            completion(.failure(RelayMacTransportError.streamAlreadyActive)); return
        }
        startMacTestFixture(format: RelayAudioFormat(sampleRateHz: 48_000,
            channelCount: 2, channelLayout: .stereoLeftRight, framesPerPacket: 480),
            systemAudio: true, completion: completion)
    }
    private var playbackBufferConfiguration = RelayPlaybackBufferConfiguration.relayV1Default
    private var lastStreamBufferConfiguration: RelayPlaybackBufferConfiguration?
    private let metrics: RelayMetricsCollector
    private let audioReceiver: AudioPacketReceiver
    private var metricsRunActive = false
    private var pingTimer: DispatchSourceTimer?
    private var pendingPings: [UUID: UInt64] = [:]
    private var secureHandshakeTimeout: DispatchWorkItem?
    private let pairingSecretProvider: () throws -> Data
    private let serverPort: NWEndpoint.Port
    var boundServerPort: NWEndpoint.Port? {
        guard let listener, case .ready = listener.state else { return nil }
        return listener.port
    }
    private var restartAfterListenerCancellation = false
    private var wantsServer = false
    private var listenerRetryPolicy = RelayListenerRetryPolicy()
    private var listenerRetryWork: DispatchWorkItem?

    var onIncomingAudioStreamState: ((Bool, RelayAudioFormat?) -> Void)?
    var onMacOutgoingAudioStreamState: ((Bool, RelayAudioFormat?) -> Void)?
    var onServerStatus: ((String) -> Void)?
    var onConnectionStatus: ((String) -> Void)?
    var onPairingCode: ((String?) -> Void)?
    var onPeerReady: ((Bool) -> Void)?
    var onPeerIdentity: ((UUID?, String) -> Void)?

    init(audioPlayer: RelayAudioPlayer,
         pairingSecretProvider: @escaping () throws -> Data = { try RelayPairingSecretStore.loadOrCreateHostSecret() },
         serverPort: NWEndpoint.Port = 5001) {
        self.pairingSecretProvider = pairingSecretProvider
        self.serverPort = serverPort
        let metrics = RelayMetricsCollector(endpoint: .macEndpoint)
        self.metrics = metrics
        self.audioReceiver = AudioPacketReceiver(audioPlayer: audioPlayer, metrics: metrics)
        audioPlayer.attach(metrics: metrics)
    }

    func setPlaybackBufferConfiguration(_ configuration: RelayPlaybackBufferConfiguration) {
        guard configuration.isValid else {
            print("Rejected invalid playback-buffer configuration")
            return
        }
        playbackBufferConfiguration = configuration
        print(
            "Playback settings for next stream:",
            configuration.initialTargetPackets,
            "packets; adaptive:",
            configuration.adaptationEnabled
        )
    }

    func disconnectPeer() {
        guard let connection else { return }
        handleDisconnect(connection)
        connection.cancel()
    }

    func rotatePairingCode() {
        do {
            // Persist the replacement before revoking the working listener. A
            // random-generation or Keychain failure must preserve existing trust.
            let secret = try RelayPairingSecretStore.generateSecret()
            try RelayPairingSecretStore.store(secret, for: .macHost)
            onPairingCode?(RelayPairingSecretStore.pairingCode(for: secret))
        } catch {
            onServerStatus?("Could not rotate the Relay pairing secret: \(error.localizedDescription)")
            return
        }

        cancelListenerRetry()

        if let connection {
            handleDisconnect(connection)
            connection.cancel()
        }
        guard let listener else {
            startServer()
            return
        }
        self.listener = nil
        listenerAwaitingRotation = listener
        restartAfterListenerCancellation = true
        listener.cancel()
    }

    func startMacTestFixture(
        format: RelayAudioFormat,
        systemAudio: Bool = false,
        completion: @escaping (Result<RelayAudioFormat, Error>) -> Void
    ) {
        guard activeSessionID != nil,
              let connection,
              peerAudioFormats.contains(format),
              RelayAudioFormat.standardCapabilities.contains(format),
              format.isValidForRelayV1 else {
            completion(.failure(RelayMacTransportError.notReadyOrUnsupportedFormat))
            return
        }
        guard pendingMacStreamRequestID == nil,
              activeMacStreamRequestID == nil else {
            completion(.failure(RelayMacTransportError.streamAlreadyActive))
            return
        }

        useSystemAudio = systemAudio
        let requestID = UUID()
        pendingMacStreamRequestID = requestID
        pendingMacStreamFormat = format
        pendingMacStreamCompletion = completion
        if systemAudio {
            usedDatagramMedia = true
            let key = RelayMediaKey.generate()
            let useGrants = peerSupportsMediaGrants
            let compact = useGrants && peerPrefersCompactPCM && RelayCompactPCM.supports(format)
            usedCompactPCM = compact
            #if DEBUG
            let copy = compact && peerSupportsChannelCopy && ProcessInfo.processInfo.arguments.contains("--relay-test-channel-copy")
            let scheduling = String(describing: RelayDTLSParameters.senderServiceClass(compact16: compact))
            logger.notice("Media scheduling \(requestID.uuidString, privacy: .public) requested=\(scheduling, privacy: .public)")
            #else
            let copy = false
            #endif
            let sender = RelayDatagramSender(streamID: requestID, key: key, metrics: metrics,
                                             usesMediaGrants: useGrants, compact16: compact, channelCopy: copy)
            mediaSender = sender
            mediaReady = false
            sender.start(onPort: { [weak self, weak connection] port in
                DispatchQueue.main.async {
                    guard let self, let connection, self.connection === connection,
                          self.pendingMacStreamRequestID == requestID else { return }
                    self.sendControlMessage(RelayControlMessage(kind: .audioFormatOffer,
                        requestID: requestID, deviceName: "RelayMac", audioFormat: format,
                        mediaOffer: RelayMediaOffer(port: port, key: key, usesMediaGrants: useGrants ? true : nil,
                                                    usesCompactPCM: compact ? true : nil,
                                                    usesChannelCopy: copy ? true : nil)), over: connection)
                }
            }, onReady: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.pendingMacStreamRequestID == requestID || self.activeMacStreamRequestID == requestID else { return }
                    self.mediaReady = true
                    let start = self.pendingMediaStart; self.pendingMediaStart = nil; start?()
                }
            }, onFailure: { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, self.pendingMacStreamRequestID == requestID || self.activeMacStreamRequestID == requestID else { return }
                    self.onSharingError?(message)
                    self.finishMacStreamNegotiation(requestID: requestID, result: .failure(
                        NSError(domain: "RelayMedia", code: 1, userInfo: [NSLocalizedDescriptionKey: message])))
                    if let connection = self.connection, self.activeMacStreamRequestID == requestID {
                        self.endMacOutgoingStream(requestID: requestID, over: connection)
                    } else {
                        self.stopMediaTransport()
                        if let connection = self.connection {
                            self.sendControlMessage(RelayControlMessage(kind: .audioStreamEnded,
                                requestID: requestID, deviceName: "RelayMac"), over: connection)
                        }
                    }
                }
            })
        } else {
            sendControlMessage(
                RelayControlMessage(
                    kind: .audioFormatOffer,
                    requestID: requestID,
                    deviceName: "RelayMac",
                    audioFormat: format
                ),
                over: connection
            )
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.pendingMacStreamRequestID == requestID else { return }
            self.systemAudioSource?.stop()
            self.systemAudioSource = nil
            self.stopMediaTransport()
            self.activeMacStreamRequestID = nil
            self.activeMacStreamFormat = nil
            self.onMacOutgoingAudioStreamState?(false, nil)
            if let connection = self.connection {
                self.sendControlMessage(
                    RelayControlMessage(
                        kind: .audioStreamEnded,
                        requestID: requestID,
                        deviceName: "RelayMac"
                    ),
                    over: connection
                )
            }
            self.finishMacStreamNegotiation(
                requestID: requestID,
                result: .failure(RelayMacTransportError.negotiationTimedOut)
            )
        }
    }

    func stopMacTestFixture() {
        stopMacTestFixture(sendEndMessage: true)
    }

    private func stopMacTestFixture(sendEndMessage: Bool) {
        stopMediaTransport()
        onAudioQueueDrained = nil
        audioSendQueue.discardPending()
        if let requestID = pendingMacStreamRequestID {
            if sendEndMessage, let connection {
                sendControlMessage(
                    RelayControlMessage(
                        kind: .audioStreamEnded,
                        requestID: requestID,
                        deviceName: "RelayMac"
                    ),
                    over: connection
                )
            }
            finishMacStreamNegotiation(
                requestID: requestID,
                result: .failure(
                    sendEndMessage
                        ? RelayMacTransportError.streamCancelled
                        : RelayMacTransportError.disconnected
                )
            )
        }
        macTestFileSource?.stop()
        macTestFileSource = nil
        systemAudioSource?.stop()
        systemAudioSource = nil
        guard let requestID = activeMacStreamRequestID else { return }
        if sendEndMessage, let connection {
            endMacOutgoingStream(requestID: requestID, over: connection)
        } else {
            activeMacStreamRequestID = nil
            activeMacStreamFormat = nil
            onMacOutgoingAudioStreamState?(false, nil)
        }
    }

    private func finishMacStreamNegotiation(
        requestID: UUID,
        result: Result<RelayAudioFormat, Error>
    ) {
        guard pendingMacStreamRequestID == requestID else { return }
        let completion = pendingMacStreamCompletion
        pendingMacStreamRequestID = nil
        pendingMacStreamFormat = nil
        pendingMacStreamCompletion = nil
        completion?(result)
    }

    private func macFixtureURL(for format: RelayAudioFormat) -> URL? {
        let name = format.channelCount == 1
            ? "relay-mono-440hz-48khz-5s"
            : "relay-stereo-left-440hz-right-880hz-48khz-5s"
        return Bundle.main.url(
            forResource: name,
            withExtension: "wav",
            subdirectory: "AudioFixtures"
        ) ?? Bundle.main.url(forResource: name, withExtension: "wav")
    }

    private func handleMacTestFixtureCompletion(
        _ result: Result<Void, Error>,
        requestID: UUID,
        over connection: NWConnection
    ) {
        guard activeMacStreamRequestID == requestID else { return }
        macTestFileSource = nil
        switch result {
        case .success:
            // A file may end with packets still queued locally. Send stream-end
            // only after those packets have completed local submission.
            onAudioQueueDrained = { [weak self, weak connection] in
                guard let self, let connection, self.connection === connection else { return }
                self.endMacOutgoingStream(requestID: requestID, over: connection)
                print("Mac test fixture completed")
            }
            finishAudioDrainIfNeeded()
        case .failure(let error):
            endMacOutgoingStream(requestID: requestID, over: connection)
            print("Mac test fixture failed:", error.localizedDescription)
        }
    }

    private func endMacOutgoingStream(requestID: UUID, over connection: NWConnection) {
        guard activeMacStreamRequestID == requestID else { return }
        stopMediaTransport()
        onAudioQueueDrained = nil
        audioSendQueue.discardPending()
        systemAudioSource?.stop()
        systemAudioSource = nil
        if self.connection === connection {
            sendControlMessage(
                RelayControlMessage(
                    kind: .audioStreamEnded,
                    requestID: requestID,
                    deviceName: "RelayMac"
                ),
                over: connection
            )
        }
        activeMacStreamRequestID = nil
        activeMacStreamFormat = nil
        onMacOutgoingAudioStreamState?(false, nil)
    }

    func stopServer() {
        wantsServer = false
        cancelListenerRetry()
        restartAfterListenerCancellation = false
        listenerAwaitingRotation?.cancel(); listenerAwaitingRotation = nil
        let previous = listener
        listener = nil
        previous?.cancel()
        disconnectPeer()
        onServerStatus?("Relay listener stopped")
    }

    func startServer() {
        wantsServer = true
        cancelListenerRetry()
        beginServerAttempt()
    }

    /// Explicit retry also works when Network.framework is still waiting. Never
    /// evict a peer merely to refresh discovery; wait for cancellation before bind.
    func retryServer() {
        guard connection == nil else {
            onServerStatus?("An iPhone is connected or connecting. Disconnect it before restarting discovery.")
            return
        }
        wantsServer = true
        cancelListenerRetry()
        guard let listener else { beginServerAttempt(); return }
        self.listener = nil
        listenerAwaitingRotation = listener
        restartAfterListenerCancellation = true
        listener.cancel()
    }

    private func cancelListenerRetry() {
        listenerRetryWork?.cancel(); listenerRetryWork = nil
        listenerRetryPolicy.reset()
    }

    private func scheduleListenerRetry(after message: String) {
        guard wantsServer else { return }
        guard let retry = listenerRetryPolicy.schedule() else {
            onServerStatus?("\(message) Automatic retries exhausted. Check the network, then choose Retry Nearby Discovery.")
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wantsServer, self.listenerRetryPolicy.consume(retry.id) else { return }
            self.listenerRetryWork = nil
            self.beginServerAttempt()
        }
        listenerRetryWork = work
        onServerStatus?("\(message) Retrying in \(retry.delaySeconds) seconds (\(listenerRetryPolicy.attemptCount)/3)…")
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(retry.delaySeconds), execute: work)
    }

    private func beginServerAttempt() {
        guard wantsServer, listener == nil, listenerAwaitingRotation == nil else { return }
        do {
            let pairingSecret = try pairingSecretProvider()
            onPairingCode?(RelayPairingSecretStore.pairingCode(for: pairingSecret))
            let parameters = try RelayTLSParameters.make(preSharedKey: pairingSecret)
            let listener = try NWListener(using: parameters, on: serverPort)
            listener.service = NWListener.Service(
                name: "Relay-" + RelayDeviceIdentity.hostID().uuidString,
                type: "_relay-audio._tcp"
            )

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                if self.listener !== listener {
                    guard case .cancelled = state,
                          self.restartAfterListenerCancellation,
                          self.listenerAwaitingRotation === listener else { return }
                }
                print("Listener state:", state)
                switch state {
                case .ready:
                    self.onServerStatus?("RelayMac is listening for nearby iPhones")
                case .waiting(let error):
                    self.onServerStatus?("Waiting for network: \(error.localizedDescription)")
                case .failed(let error):
                    self.listener = nil
                    listener.cancel()
                    self.scheduleListenerRetry(after: "Relay listener failed: \(error.localizedDescription).")
                case .cancelled:
                    self.onServerStatus?("Relay listener stopped")
                    if self.restartAfterListenerCancellation {
                        self.restartAfterListenerCancellation = false
                        self.listenerAwaitingRotation = nil
                        self.startServer()
                    }
                default:
                    break
                }
            }

            listener.serviceRegistrationUpdateHandler = { [weak self, weak listener] change in
                guard let self, let listener, self.listener === listener else { return }
                switch change {
                case .add(let endpoint):
                    self.onServerStatus?("Available as RelayMac · \(endpoint.debugDescription)")
                case .remove:
                    self.onServerStatus?("RelayMac is not currently discoverable")
                @unknown default:
                    self.onServerStatus?("RelayMac service availability changed")
                }
            }

            listener.newConnectionHandler = { [weak self, weak listener] newConnection in
                guard let self, let listener, self.listener === listener else {
                    newConnection.cancel()
                    return
                }

                // Do not let an unauthenticated inbound socket replace an active
                // or handshaking peer. The current connection's timeout releases
                // the slot if TLS pairing never completes.
                guard self.connection == nil else {
                    print("Rejected additional peer while Relay is connected or authenticating")
                    newConnection.cancel()
                    return
                }

                print("New connection received")
                self.onConnectionStatus?("iPhone connected · validating Relay session…")

                // V1 intentionally supports one active peer. Reset decoder state when that
                // peer changes so partial bytes from an old TCP stream cannot leak into a new one.
                self.stopMacTestFixture(sendEndMessage: false)
                self.finishMetricsRun()
                self.connection?.cancel()
                self.connection = newConnection
                self.audioSendQueueHighWaterPackets = 0
                self.audioSendQueueOverflowCount = 0
                self.maximumAudioSendCompletionNanoseconds = 0
                self.usedDatagramMedia = false
                self.usedCompactPCM = false
                self.startSecureHandshakeTimeout(for: newConnection)
                self.streamDecoder = RelayStreamDecoder()
                self.nextControlSequence = 0
                self.activeSessionID = nil
                self.peerAudioFormats = []
                self.peerSupportsMediaGrants = false
                self.peerPrefersCompactPCM = false
                self.peerSupportsChannelCopy = false
                self.activeAudioFormat = nil
                self.lastNegotiatedAudioFormat = nil
                self.activeAudioStreamRequestID = nil
                self.activeMacStreamRequestID = nil
                self.activeMacStreamFormat = nil
                self.pendingMacStreamRequestID = nil
                self.pendingMacStreamFormat = nil
                self.pendingMacStreamCompletion = nil
                self.lastMacSendAudioFormat = nil
                self.lastStreamBufferConfiguration = nil
                self.pendingPings.removeAll()
                self.audioReceiver.resetForNewSession()
                self.onIncomingAudioStreamState?(false, nil)

                newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
                    guard let self, let newConnection, self.connection === newConnection else {
                        return
                    }

                    switch state {
                    case .ready:
                        self.cancelSecureHandshakeTimeout()
                        self.transferReport = newConnection.startDataTransferReport()
                        self.metrics.beginRun()
                        self.metricsRunActive = true
                        self.startPingTimer(for: newConnection)
                        self.receiveData(from: newConnection)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak newConnection] in
                            guard let self, let newConnection, self.connection === newConnection,
                                  self.activeSessionID == nil else { return }
                            self.metrics.recordConnectionFailure()
                            self.handleDisconnect(newConnection, status: "Relay compatibility check timed out. Update both apps and reconnect.")
                            newConnection.cancel()
                        }
                    case .failed(let error):
                        if !self.metricsRunActive {
                            self.metrics.beginRun()
                            self.metricsRunActive = true
                        }
                        self.metrics.recordConnectionFailure()
                        print("Connection failed:", error)
                        self.handleDisconnect(newConnection)
                    case .cancelled:
                        self.handleDisconnect(newConnection)
                    default:
                        break
                    }
                }

                newConnection.start(queue: .main)
            }

            self.listener = listener
            listener.start(queue: .main)
        } catch {
            print("Failed to start listener:", error)
            let message = "Could not start Relay listener: \(error.localizedDescription)."
            if error is RelayPairingSecretError { onServerStatus?(message) }
            else { scheduleListenerRetry(after: message) }
        }
    }

    private func send(_ packet: RelayPacket, over connection: NWConnection) {
        guard self.connection === connection else { return }
        if packet.type == .audio {
            guard audioSendQueue.enqueue(packet) else {
                audioSendQueueOverflowCount += 1
                logger.error("Audio send queue full: pending=\(self.audioSendQueue.pendingCount) inFlight=\(self.audioSendQueue.inFlightCount) maxLocalCompletionNs=\(self.maximumAudioSendCompletionNanoseconds)")
                onSharingError?("Relay's audio send queue filled before sends completed. Sharing stopped to avoid accumulating delay. Reconnect and retry.")
                disconnectPeer()
                return
            }
            audioSendQueueHighWaterPackets = max(audioSendQueueHighWaterPackets, audioSendQueue.count)
            drainAudioSends(over: connection)
        } else {
            submit(packet, over: connection, sendToken: nil)
        }
    }

    private func drainAudioSends(over connection: NWConnection) {
        guard self.connection === connection else { return }
        while let submission = audioSendQueue.nextSubmission() {
            submit(submission.packet, over: connection, sendToken: submission.token)
        }
        finishAudioDrainIfNeeded()
    }

    private func finishAudioDrainIfNeeded() {
        guard audioSendQueue.count == 0 else { return }
        let completion = onAudioQueueDrained
        onAudioQueueDrained = nil
        completion?()
    }

    private func submit(_ packet: RelayPacket, over connection: NWConnection, sendToken: UUID?) {
        let encodedPacket = RelayPacketCodec.encode(packet)
        guard encodedPacket.count <= RelayFramer.maximumFrameSize else {
            if let sendToken { audioSendQueue.complete(sendToken) }
            return
        }
        let framedData = RelayFramer.frame(encodedPacket)
        let submittedAt = DispatchTime.now().uptimeNanoseconds
        connection.send(content: framedData, completion: .contentProcessed { [weak self, sendToken] error in
            guard let self, self.connection === connection else { return }
            if let sendToken {
                self.audioSendQueue.complete(sendToken)
                let elapsed = DispatchTime.now().uptimeNanoseconds - submittedAt
                self.metrics.recordTiming(.audioSendCompletion, nanoseconds: elapsed)
                self.maximumAudioSendCompletionNanoseconds = max(
                    self.maximumAudioSendCompletionNanoseconds,
                    elapsed)
            }
            if let error {
                self.metrics.recordSendFailure()
                self.onSharingError?("Connection failed: \(error.localizedDescription). Reconnect your iPhone.")
                self.disconnectPeer()
                print("Send error:", error)
            } else {
                self.metrics.recordSendCompleted(
                    type: packet.type,
                    payloadBytes: packet.payload.count,
                    encodedPacketBytes: encodedPacket.count,
                    framedBytes: framedData.count
                )
                if sendToken != nil { self.drainAudioSends(over: connection) }
            }
        })
    }

    private func sendMacAudioPacket(
        _ packet: RelayPacket,
        streamRequestID: UUID,
        over connection: NWConnection
    ) {
        guard activeMacStreamRequestID == streamRequestID,
              let format = activeMacStreamFormat,
              packet.type == .audio,
              packet.payload.count > 0,
              packet.payload.count % format.bytesPerFrame == 0,
              packet.payload.count <= format.maximumPayloadBytes else {
            print("Refused a Mac audio packet outside its negotiated stream")
            return
        }
        send(packet, over: connection)
    }

    private func sendControlMessage(
        _ message: RelayControlMessage,
        over connection: NWConnection
    ) {
        do {
            let payload = try RelayControlCodec.encode(message)
            let packet = RelayPacket(
                type: .control,
                sequence: nextControlSequence,
                payload: payload
            )
            nextControlSequence &+= 1
            send(packet, over: connection)
        } catch {
            print("Failed to encode control message:", error)
        }
    }

    private func receiveData(from connection: NWConnection) {
        guard self.connection === connection else { return }
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 64 * 1024
        ) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.connection === connection else {
                return
            }

            if let data, !data.isEmpty {
                self.metrics.recordTransportBytesReceived(data.count)
                self.processReceivedData(data, from: connection)
            }

            if let error {
                self.metrics.recordReceiveFailure()
                print("Receive error:", error)
                self.handleDisconnect(connection)
                return
            }

            if isComplete {
                print("Connection closed")
                self.handleDisconnect(connection)
                return
            }

            self.receiveData(from: connection)
        }
    }

    private func processReceivedData(_ data: Data, from connection: NWConnection) {
        // Keep framing behavior centralized in RelayCore instead of maintaining a second parser.
        for encodedPacket in streamDecoder.append(data) {
            // A preceding frame in this same TCP read may have rejected and
            // retired the connection. Do not admit its remaining buffered frames.
            guard self.connection === connection else { return }
            guard let packet = RelayPacketCodec.decode(encodedPacket) else {
                metrics.recordPacketDecodeFailure()
                print("Failed to decode Relay packet")
                continue
            }

            metrics.recordPacketDecoded(type: packet.type, payloadBytes: packet.payload.count)

            switch packet.type {
            case .audio:
                guard activeSessionID != nil else { continue }
                audioReceiver.receive(packet)
            case .control:
                handleControlPacket(packet, over: connection)
            }
        }
    }

    private func handleControlPacket(
        _ packet: RelayPacket,
        over connection: NWConnection
    ) {
        let message: RelayControlMessage
        do {
            message = try RelayControlCodec.decode(packet.payload)
        } catch {
            metrics.recordControlDecodeFailure()
            print("Failed to decode Relay control message:", error)
            return
        }

        guard message.protocolVersion == RelayControlMessage.currentProtocolVersion else {
            metrics.recordConnectionFailure()
            handleDisconnect(connection, status: "Relay versions are incompatible. Update both apps and reconnect.")
            connection.cancel()
            return
        }

        // TLS authentication does not yet establish application compatibility.
        guard activeSessionID != nil || message.kind == .hello else { return }

        switch message.kind {
        case .sharingStartResult: break
        case .startSharing:
            guard message.sessionID == activeSessionID else { return }
            if remoteSharingRequestID == message.requestID {
                if let response = remoteSharingResponse { sendControlMessage(response, over: connection) }
                return
            }
            guard remoteSharingRequestID == nil || remoteSharingResponse != nil else {
                sendControlMessage(RelayControlMessage(kind: .sharingStartResult, requestID: message.requestID,
                    rejectionReason: "Mac audio is already starting. Wait or cancel and retry.", sessionID: activeSessionID), over: connection)
                return
            }
            remoteSharingRequestID = message.requestID
            remoteSharingResponse = nil
            let complete: (String?) -> Void = { [weak self, weak connection] error in
                guard let self, let connection, self.connection === connection,
                      self.activeSessionID == message.sessionID,
                      self.remoteSharingRequestID == message.requestID else { return }
                let response = RelayControlMessage(kind: .sharingStartResult, requestID: message.requestID,
                    rejectionReason: error, sessionID: message.sessionID)
                self.remoteSharingResponse = response
                self.sendControlMessage(response, over: connection)
            }
            if let onStartSharingRequest { onStartSharingRequest(complete) }
            else { complete("Open Relay on your Mac to start sharing.") }
        case .listeningState:
            guard message.requestID == activeMacStreamRequestID,
                  mediaSender != nil, let paused = message.playbackPaused else { return }
            mediaSender?.noteListeningPaused(paused)
            onRemoteListeningState?(paused)
            onRemotePlaybackStatus?(paused ? "iPhone listening paused · Mac output stays muted" : "iPhone listening resumed")
            playbackController.setPaused(paused, streamID: message.requestID) { [weak self, weak connection] paused, status in
                guard let self, let connection, self.connection === connection,
                      self.activeMacStreamRequestID == message.requestID else { return }
                self.onRemotePlaybackStatus?(status)
                self.sendControlMessage(RelayControlMessage(kind: .sourcePlaybackStatus,
                    requestID: message.requestID, deviceName: "RelayMac",
                    playbackPaused: paused, playbackStatus: status), over: connection)
            }
        case .sourcePlaybackStatus:
            break
        case .hello:
            activeSessionID = message.requestID
            cancelListenerRetry()
            onPeerIdentity?(message.deviceID, String((message.deviceName ?? "iPhone").prefix(80)))
            peerSupportsMediaGrants = message.supportsMediaGrants == true
            peerPrefersCompactPCM = message.supportsCompactPCM == true
            peerSupportsChannelCopy = message.supportsChannelCopy == true
            peerAudioFormats = (message.supportedAudioFormats ?? []).filter(\.isValidForRelayV1)
            onPeerReady?(true)
            print("Hello Relay received from:", message.deviceName ?? "unknown peer")
            onConnectionStatus?("Connected to \(message.deviceName ?? "Relay iPhone")")
            let acknowledgement = RelayControlMessage(
                kind: .helloAck,
                requestID: message.requestID,
                deviceName: "RelayMac",
                deviceID: RelayDeviceIdentity.hostID(),
                supportedAudioFormats: RelayAudioFormat.standardCapabilities
            )
            sendControlMessage(acknowledgement, over: connection)

        case .helloAck:
            print("Received unexpected Hello Relay acknowledgement from peer")

        case .audioFormatOffer:
            guard let format = message.audioFormat,
                  activeSessionID != nil,
                  activeAudioStreamRequestID == nil,
                  format.isValidForRelayV1,
                  peerAudioFormats.contains(format),
                  RelayAudioFormat.standardCapabilities.contains(format) else {
                rejectAudioFormatOffer(
                    message,
                    reason: "The format is missing, invalid, or unsupported by RelayMac.",
                    over: connection
                )
                return
            }

            do {
                activeAudioFormat = nil
                activeAudioStreamRequestID = nil
                try audioReceiver.beginStream(
                    format: format,
                    bufferConfiguration: playbackBufferConfiguration
                )
                activeAudioFormat = format
                lastNegotiatedAudioFormat = format
                activeAudioStreamRequestID = message.requestID
                lastStreamBufferConfiguration = playbackBufferConfiguration
                onIncomingAudioStreamState?(true, format)
                sendControlMessage(
                    RelayControlMessage(
                        kind: .audioFormatAccepted,
                        requestID: message.requestID,
                        deviceName: "RelayMac",
                        audioFormat: format
                    ),
                    over: connection
                )
                print("Accepted audio format:", format.description)
            } catch {
                activeAudioFormat = nil
                activeAudioStreamRequestID = nil
                onIncomingAudioStreamState?(false, nil)
                rejectAudioFormatOffer(
                    message,
                    reason: error.localizedDescription,
                    over: connection
                )
            }

        case .audioFormatAccepted:
            guard let format = message.audioFormat,
                  message.requestID == pendingMacStreamRequestID,
                  format == pendingMacStreamFormat else {
                print("Ignoring unmatched Mac audio-format acceptance")
                return
            }
            activeMacStreamRequestID = message.requestID
            activeMacStreamFormat = format
            lastMacSendAudioFormat = format
            if useSystemAudio {
                let requestID = message.requestID
                let start: () -> Void = { [weak self, weak connection] in
                    guard let self, let connection else { return }
                    self.startSystemAudioStream(requestID: requestID, format: format, over: connection)
                }
                if mediaReady { start() } else { pendingMediaStart = start }
                return
            }
            onMacOutgoingAudioStreamState?(true, format)
            guard let fixtureURL = macFixtureURL(for: format) else {
                endMacOutgoingStream(requestID: message.requestID, over: connection)
                finishMacStreamNegotiation(
                    requestID: message.requestID,
                    result: .failure(RelayMacTransportError.fixtureMissing)
                )
                return
            }

            do {
                let source = try RelayMacTestFileSource(url: fixtureURL, wireFormat: format)
                macTestFileSource = source
                source.start(
                    onPacket: { [weak self, weak connection] packet in
                        guard let self, let connection else { return }
                        // The file source emits on its private timer queue. Keep
                        // transport session state serialized with the UI and
                        // Network.framework callbacks on the main queue.
                        DispatchQueue.main.async { [weak self, weak connection] in
                            guard let self, let connection else { return }
                            self.sendMacAudioPacket(
                                packet,
                                streamRequestID: message.requestID,
                                over: connection
                            )
                        }
                    },
                    onCompletion: { [weak self, weak connection] result in
                        guard let self, let connection else { return }
                        DispatchQueue.main.async {
                            self.handleMacTestFixtureCompletion(
                                result,
                                requestID: message.requestID,
                                over: connection
                            )
                        }
                    }
                )
                finishMacStreamNegotiation(
                    requestID: message.requestID,
                    result: .success(format)
                )
                print("Mac test fixture started:", format.description)
            } catch {
                endMacOutgoingStream(requestID: message.requestID, over: connection)
                finishMacStreamNegotiation(
                    requestID: message.requestID,
                    result: .failure(error)
                )
            }

        case .audioFormatRejected:
            guard message.requestID == pendingMacStreamRequestID else {
                print("Ignoring unmatched Mac audio-format rejection")
                return
            }
            finishMacStreamNegotiation(
                requestID: message.requestID,
                result: .failure(
                    RelayMacTransportError.peerRejectedFormat(message.rejectionReason)
                )
            )

        case .audioStreamEnded:
            // Either endpoint can end one identified stream. DTLS closure may
            // reach the receiver before the reliable stream-end control message.
            if activeMacStreamRequestID == message.requestID || pendingMacStreamRequestID == message.requestID {
                finishMacStreamNegotiation(requestID: message.requestID,
                    result: .failure(RelayMacTransportError.peerRejectedFormat("The iPhone stopped this audio stream.")))
                stopMacTestFixture(sendEndMessage: false)
                return
            }
            guard activeAudioStreamRequestID == message.requestID,
                  activeAudioFormat != nil else {
                print("Ignoring an unmatched or stale audio stream end")
                return
            }
            audioReceiver.endStream()
            activeAudioFormat = nil
            activeAudioStreamRequestID = nil
            onIncomingAudioStreamState?(false, nil)
            print("Audio stream ended")

        case .ping:
            let pong = RelayControlMessage(
                kind: .pong,
                requestID: message.requestID,
                deviceName: "RelayMac"
            )
            sendControlMessage(pong, over: connection)

        case .pong:
            guard let startedAt = pendingPings.removeValue(forKey: message.requestID) else {
                print("Ignoring unmatched Relay pong:", message.requestID)
                return
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= startedAt {
                metrics.recordRoundTripTime(nanoseconds: now - startedAt)
            }
        }
    }

    private func rejectAudioFormatOffer(
        _ message: RelayControlMessage,
        reason: String,
        over connection: NWConnection
    ) {
        sendControlMessage(
            RelayControlMessage(
                kind: .audioFormatRejected,
                requestID: message.requestID,
                deviceName: "RelayMac",
                rejectionReason: reason
            ),
            over: connection
        )
        print("Rejected audio format offer:", reason)
    }

    private func startPingTimer(for connection: NWConnection) {
        stopPingTimer()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection else { return }
            self.sendPing(over: connection)
        }
        pingTimer = timer
        timer.resume()
    }

    private func startSecureHandshakeTimeout(for connection: NWConnection) {
        cancelSecureHandshakeTimeout()
        let timeout = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection else { return }
            if !self.metricsRunActive {
                self.metrics.beginRun()
                self.metricsRunActive = true
            }
            self.metrics.recordConnectionFailure()
            self.handleDisconnect(
                connection,
                status: "Secure connection timed out. Check the iPhone pairing code."
            )
            connection.cancel()
        }
        secureHandshakeTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
    }

    private func cancelSecureHandshakeTimeout() {
        secureHandshakeTimeout?.cancel()
        secureHandshakeTimeout = nil
    }

    private func sendPing(over connection: NWConnection) {
        let now = DispatchTime.now().uptimeNanoseconds
        let timeout: UInt64 = 5_000_000_000
        let expired = pendingPings.compactMap { id, startedAt in
            now >= startedAt && now - startedAt >= timeout ? id : nil
        }
        for id in expired {
            pendingPings.removeValue(forKey: id)
            metrics.recordRoundTripTimeout()
        }

        guard pendingPings.count < 4 else { return }
        let ping = RelayControlMessage(kind: .ping, deviceName: "RelayMac")
        pendingPings[ping.requestID] = now
        sendControlMessage(ping, over: connection)
    }

    private func stopPingTimer() {
        pingTimer?.setEventHandler {}
        pingTimer?.cancel()
        pingTimer = nil
    }

    @discardableResult
    func exportMetricsReport() -> URL? {
        guard metricsRunActive else { return nil }
        return writeMetricsReport()
    }

    private func finishMetricsRun() {
        stopPingTimer()
        pendingPings.removeAll()
        guard metricsRunActive else { return }
        metricsRunActive = false

        // A single unified-log entry can truncate a large JSON report. Only
        // export bounded timing data at disconnect, off the media worker.
        let streamEncoder = JSONEncoder()
        streamEncoder.outputFormatting = [.withoutEscapingSlashes]
        if let stream = metrics.snapshot().counters.lastMediaStream,
           let data = try? streamEncoder.encode(stream) {
            let id = stream.streamID.uuidString
            #if DEBUG
            // Preserve the reader's 256-part bound even with a full dispatch trace.
            let size = max(640, (data.count + 255) / 256)
            #else
            let size = 640
            #endif
            let parts = (data.count + size - 1) / size
            for index in 0..<parts {
                let chunk = String(decoding: data[(index * size)..<min(data.count, (index + 1) * size)], as: UTF8.self)
                logger.notice("Media diagnostics \(id, privacy: .public) \(index + 1)/\(parts) \(chunk, privacy: .public)")
            }
        }
        if let timings = metrics.snapshot().counters.pipelineTimings,
           let json = try? JSONEncoder().encode(timings),
           let text = String(data: json, encoding: .utf8) {
            logger.notice("Pipeline timings at disconnect: \(text, privacy: .public)")
        }
        if let events = metrics.snapshot().counters.mediaEvents,
           let json = try? JSONEncoder().encode(events),
           let text = String(data: json, encoding: .utf8) {
            logger.notice("Media events at disconnect: \(text, privacy: .public)")
        }

        _ = writeMetricsReport()
    }

    private func writeMetricsReport() -> URL? {
        let sendFormat = lastMacSendAudioFormat?.description ?? "not negotiated"
        let receiveFormat = lastNegotiatedAudioFormat?.description ?? "not negotiated"
        var context = [
            "implementationID": RelayBuildIdentity.current,
            "transport": "Network.framework TLS 1.2 PSK over TCP",
            "mediaTransport": usedDatagramMedia ? "DTLS 1.2 PSK / UDP, adaptive receiver deadline" : "TCP diagnostics",
            "mediaWirePCM": usedCompactPCM ? "s16le" : "f32le",
            "mediaServiceClass": usedDatagramMedia ? String(describing: RelayDTLSParameters.senderServiceClass(compact16: usedCompactPCM)) : "not used",
            "networkServiceClass": connection.map { String(describing: $0.parameters.serviceClass) } ?? "disconnected",
            "endpoint": "macOS peer",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "appBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "audioFormat": "send: \(sendFormat); receive: \(receiveFormat)",
            "macSendAudioFormat": sendFormat,
            "macReceiveAudioFormat": receiveFormat,
            "audioSendQueueCapacityPackets": String(audioSendQueue.capacity),
            "audioSendQueueHighWaterPackets": String(audioSendQueueHighWaterPackets),
            "audioSendQueueOverflowCount": String(audioSendQueueOverflowCount),
            "maximumAudioSendCompletionNanoseconds": String(maximumAudioSendCompletionNanoseconds)
        ]
        if let activeSessionID {
            context["peerSessionID"] = activeSessionID.uuidString
        }
        if let bufferConfiguration = lastStreamBufferConfiguration {
            context["playbackBufferInitialTargetPackets"] = String(
                bufferConfiguration.initialTargetPackets
            )
            context["playbackBufferAdaptationEnabled"] = String(
                bufferConfiguration.adaptationEnabled
            )
            context["playbackBufferMinimumTargetPackets"] = String(
                bufferConfiguration.minimumTargetPackets
            )
            context["playbackBufferMaximumTargetPackets"] = String(
                bufferConfiguration.maximumTargetPackets
            )
        }
        mediaSender?.publishDiagnostics()
        let report = metrics.makeReport(context: context)
        let snapshot = report.snapshot
        let filename = "relay-metrics-mac-\(snapshot.runID.uuidString).json"
        guard let directory = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else {
            print("Could not locate Documents directory for metrics report")
            return nil
        }

        let uniqueFilename = filename.replacingOccurrences(
            of: ".json",
            with: "-\(UUID().uuidString).json"
        )
        let url = directory.appendingPathComponent(uniqueFilename)
        do {
            try report.writeJSON(to: url)
            print("Saved Relay metrics report:", url.path)
            return url
        } catch {
            print("Could not save Relay metrics report:", error)
            return nil
        }
    }

    private func handleDisconnect(
        _ connection: NWConnection,
        status: String = "Disconnected from iPhone"
    ) {
        guard self.connection === connection else { return }
        cancelSecureHandshakeTimeout()
        remoteSharingRequestID = nil; remoteSharingResponse = nil
        collectTransferReport()
        stopMacTestFixture(sendEndMessage: false)
        finishMetricsRun()
        audioReceiver.resetForNewSession()
        onIncomingAudioStreamState?(false, nil)
        onMacOutgoingAudioStreamState?(false, nil)
        activeAudioFormat = nil
        lastNegotiatedAudioFormat = nil
        activeAudioStreamRequestID = nil
        lastMacSendAudioFormat = nil
        activeMacStreamFormat = nil
        activeMacStreamRequestID = nil
        peerAudioFormats = []
        peerSupportsMediaGrants = false
        peerPrefersCompactPCM = false
        peerSupportsChannelCopy = false
        self.connection = nil
        audioSendQueue.reset()
        self.streamDecoder = RelayStreamDecoder()
        self.nextControlSequence = 0
        self.activeSessionID = nil
        onConnectionStatus?(status)
        onPeerReady?(false)
    }

    private func collectTransferReport() {
        guard let report = transferReport else { return }
        transferReport = nil
        // Capture the old run's identity. A late diagnostic must never be
        // attributed to a new connection or mutate its live counters.
        let run = metrics.snapshot().runID.uuidString
        let session = activeSessionID?.uuidString ?? "not-negotiated"
        let logger = self.logger
        report.collect(queue: .global(qos: .utility)) { report in
            for path in report.pathReports {
                logger.notice("TCP report run=\(run, privacy: .public) session=\(session, privacy: .public) durationSeconds=\(report.duration) interface=\(path.interface.name, privacy: .public) sentBytes=\(path.sentTransportByteCount) retransmittedBytes=\(path.retransmittedTransportByteCount) duplicateReceivedBytes=\(path.receivedTransportDuplicateByteCount) outOfOrderReceivedBytes=\(path.receivedTransportOutOfOrderByteCount) smoothedRTTSeconds=\(path.transportSmoothedRTT) minimumRTTSeconds=\(path.transportMinimumRTT)")
            }
        }
    }

    private func startSystemAudioStream(requestID: UUID, format: RelayAudioFormat, over connection: NWConnection) {
        guard self.connection === connection, activeMacStreamRequestID == requestID,
              let sender = mediaSender else { return }
        // Capture this stream's thread-safe sender, never the mutable MainActor
        // transport. A retired source cannot deliver into a replacement stream.
        let source = RelaySystemAudioSource(onPackets: { [sender] packets in
            sender.send(packets)
        }, onFailure: { [weak self, weak connection] message in
            guard let self, let connection, self.connection === connection,
                  self.activeMacStreamRequestID == requestID else { return }
            self.onSharingError?(message)
            self.endMacOutgoingStream(requestID: requestID, over: connection)
            self.finishMacStreamNegotiation(requestID: requestID,
                result: .failure(NSError(domain: "RelayCapture", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])))
        }, onTiming: { [metrics = self.metrics] stage, nanoseconds in
            metrics.recordTiming(stage, nanoseconds: nanoseconds)
        })
        systemAudioSource = source
        Task { @MainActor [weak self, weak connection] in
            do {
                try await source.start()
                guard let self, let connection, self.connection === connection,
                      self.activeMacStreamRequestID == requestID else { source.stop(); return }
                self.onMacOutgoingAudioStreamState?(true, format)
                self.finishMacStreamNegotiation(requestID: requestID, result: .success(format))
            } catch {
                guard let self, let connection, self.connection === connection,
                      self.activeMacStreamRequestID == requestID else { return }
                self.endMacOutgoingStream(requestID: requestID, over: connection)
                self.finishMacStreamNegotiation(requestID: requestID, result: .failure(error))
            }
        }
    }

    private func stopMediaTransport() {
        playbackController.end()
        onRemotePlaybackStatus?(nil)
        pendingMediaStart = nil; mediaReady = false
        mediaSender?.stop(); mediaSender = nil
    }
}

private enum RelayMacTransportError: LocalizedError {
    case notReadyOrUnsupportedFormat
    case streamAlreadyActive
    case negotiationTimedOut
    case streamCancelled
    case disconnected
    case fixtureMissing
    case peerRejectedFormat(String?)

    var errorDescription: String? {
        switch self {
        case .notReadyOrUnsupportedFormat:
            "RelayMac is not connected to a compatible peer for this format."
        case .streamAlreadyActive:
            "A Mac-to-iOS test fixture is already starting or active."
        case .negotiationTimedOut:
            "The iPhone did not accept the Mac audio format in time."
        case .streamCancelled:
            "The Mac-to-iOS stream was cancelled."
        case .disconnected:
            "The peer disconnected before the Mac audio stream started."
        case .fixtureMissing:
            "The selected bundled Mac audio fixture is missing."
        case .peerRejectedFormat(let reason):
            reason ?? "The iPhone rejected the Mac audio format."
        }
    }
}
