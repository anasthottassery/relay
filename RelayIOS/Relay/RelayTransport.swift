//
//  RelayTransport.swift
//  Relay
//
//  Created by Anas on 12/08/26.
//

import Foundation
import Network
import RelayCore
import RelaySecurity
import AVFoundation
import UIKit

enum RelayCompactAudioSetting {
    static let key = "relay.media.compact16"
    #if DEBUG
    static let defaultValue = true
    #else
    static let defaultValue = false
    #endif
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }
}

extension RelayPlaybackPriority {
    static let settingsKey = "relay.playback.priority"

    static var preferred: Self {
        UserDefaults.standard.string(forKey: settingsKey).flatMap(Self.init(rawValue:)) ?? .video
    }
}

final class RelayTransport {
    static let shared = RelayTransport()

    private var connection: NWConnection?
    private let pairingSecretProvider: () throws -> Data?
    private var expectedDeviceID: UUID?
    private(set) var authenticatedDeviceID: UUID?
    private var streamDecoder = RelayStreamDecoder()
    private var nextControlSequence: UInt32 = 0
    private var pendingHelloRequestID: UUID?
    private var activeSessionID: UUID?
    private var peerDeviceName: String?
    private var sharingStartRequestID: UUID?
    private var sharingStartTimeout: Task<Void, Never>?
    var onSharingStartResult: ((String?) -> Void)?
    private var lastConnectionControlUpdate = Date.distantPast
    private var peerAudioFormats: [RelayAudioFormat]?
    private var activeAudioFormat: RelayAudioFormat?
    private var activeAudioStreamRequestID: UUID?
    private var lastIOSSendAudioFormat: RelayAudioFormat?
    private var activeMacAudioFormat: RelayAudioFormat?
    private var activeMacAudioStreamRequestID: UUID?
    private var lastIOSReceiveAudioFormat: RelayAudioFormat?
    private var pendingAudioFormatRequestID: UUID?
    private var pendingAudioFormat: RelayAudioFormat?
    private var pendingAudioFormatCompletion: ((Result<RelayAudioFormat, Error>) -> Void)?
    private let metrics: RelayMetricsCollector
    private let audioReceiver: RelayIOSAudioPacketReceiver
    private let mediaPlayer: RelayIOSLiveAudioPlayer
    private var mediaReceiver: RelayDatagramReceiver?
    private var advertisedCompactPCM = false
    private var advertisedChannelCopy = false
    private var metricsRunActive = false
    private var metricsContext: [String: String] = [:]
    private var pingTimer: DispatchSourceTimer?
    private var pendingPings: [UUID: UInt64] = [:]
    private var secureHandshakeTimeout: DispatchWorkItem?
    private var audioObservers: [NSObjectProtocol] = []
    private(set) var listeningState = RelayListeningState()
    var onListeningState: ((RelayListeningState, String?) -> Void)?
    var onSourcePlaybackStatus: ((String?) -> Void)?
    private let liveActivity = RelayLiveActivityController()
    var onLiveActivityStatus: ((String?) -> Void)?
    var isReceivingMacAudio: Bool { activeMacAudioStreamRequestID != nil }

    var onPeerAudioFormats: (([RelayAudioFormat]?) -> Void)?
    var onMacAudioStreamState: ((Bool, RelayAudioFormat?) -> Void)?
    var onConnectionStatus: ((String) -> Void)?
    var onConnectionPhase: ((RelayConnectionPhase) -> Void)?
    private(set) var connectionPhase: RelayConnectionPhase = .disconnected {
        didSet {
            publishConnectionControl()
            onConnectionPhase?(connectionPhase)
        }
    }

    init(pairingSecretProvider: @escaping () throws -> Data? = { try RelayPairingSecretStore.load(for: .iosPeer) }) {
        self.pairingSecretProvider = pairingSecretProvider
        print("Relay implementation:", RelayBuildIdentity.current)
        RelayConnectionControlSnapshot.disconnected.write()
        let metrics = RelayMetricsCollector(endpoint: .iosEndpoint)
        self.metrics = metrics
        let player = RelayIOSAudioPlayer(metrics: metrics)
        self.mediaPlayer = RelayIOSLiveAudioPlayer(metrics: metrics)
        self.audioReceiver = RelayIOSAudioPacketReceiver(
            audioPlayer: player,
            metrics: metrics
        )
        observeAudioLifecycle()
        liveActivity.onAvailability = { [weak self] in self?.onLiveActivityStatus?($0) }
        liveActivity.update(streamID: nil, state: listeningState)
        RelayActivityActions.apply = { [weak self] streamID, paused in
            guard let self, self.activeMacAudioStreamRequestID?.uuidString == streamID else {
                throw RelayActivityControlError.streamUnavailable
            }
            if paused { self.pauseListening() } else { self.resumeListening() }
            if !paused && self.listeningState.phase != .playing {
                throw RelayActivityControlError.audioUnavailable
            }
        }
    }

    deinit {
        for observer in audioObservers { NotificationCenter.default.removeObserver(observer) }
    }

    func pauseListening() {
        let previous = listeningState
        listeningState.pause()
        if listeningState != previous { applyListeningState() }
    }

    func resumeListening() {
        let previous = listeningState
        listeningState.resume()
        if listeningState != previous { applyListeningState() }
    }

    func applicationBecameActive() {
        // Recovery is available from explicit Resume (including AudioPlaybackIntent),
        // not gated on foreground entry or a potentially missing end notification.
        liveActivity.refresh()
    }

    private func publishListeningState(error: String? = nil) {
        publishConnectionControl()
        onListeningState?(listeningState, error)
        liveActivity.update(streamID: activeMacAudioStreamRequestID, state: listeningState)
    }

    private func applyListeningState() {
        guard let mediaReceiver, let format = activeMacAudioFormat else { return }
        // Closing playback is not a transport or stream-end operation.
        mediaReceiver.setPlayoutEnabled(false)
        mediaPlayer.stop()
        var failure: String?
        if listeningState.phase == .playing {
            do {
                try mediaPlayer.start(format: format, priority: mediaReceiver.playbackPriority,
                                      streamID: activeMacAudioStreamRequestID)
                mediaReceiver.setPlayoutEnabled(true)
            } catch {
                listeningState.pause(reason: .audioUnavailable)
                failure = "Audio is unavailable. Tap Resume after your call or other audio finishes."
                print("Relay playback resume failed:", error.localizedDescription)
            }
        }
        publishListeningState(error: failure)
        sendCurrentListeningState()
    }

    private func sendCurrentListeningState() {
        if let streamID = activeMacAudioStreamRequestID {
            onSourcePlaybackStatus?(listeningState.phase == .paused ? "Pausing your Mac’s player…" : "Resuming your Mac’s player…")
            sendControlMessage(RelayControlMessage(kind: .listeningState, requestID: streamID,
                deviceName: "RelayIOS", playbackPaused: listeningState.phase == .paused))
        }
    }

    private func observeAudioLifecycle() {
        let center = NotificationCenter.default
        audioObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, self.mediaReceiver != nil,
                      let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                let previous = self.listeningState
                if type == .began { self.listeningState.interruptionBegan() }
                else if type == .ended {
                    let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    self.listeningState.interruptionEnded(shouldResume:
                        AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume))
                }
                if self.listeningState != previous { self.applyListeningState() }
            }
        })
        audioObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                self.listeningState.pause(reason: .routeChanged)
                self.applyListeningState()
            }
        })
        audioObservers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.listeningState.pause(reason: .audioUnavailable)
                self?.applyListeningState()
            }
        })
        audioObservers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: nil, queue: .main) { [weak self] notification in
            guard let engine = notification.object as? AVAudioEngine else { return }
            let identifier = ObjectIdentifier(engine)
            // Let an accompanying interruption/route notification establish its
            // reason first. Never restart audio merely because the graph changed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, self.listeningState.phase == .playing,
                      self.mediaPlayer.isStoppedEngine(identifier) else { return }
                self.listeningState.pause(reason: .audioUnavailable)
                self.applyListeningState()
            }
        })
    }

    func connect(to host: String) {
        guard let port = NWEndpoint.Port(rawValue: 5001) else {
            print("Invalid port")
            return
        }

        connect(to: .hostPort(host: NWEndpoint.Host(host), port: port))
    }

    func connect(to endpoint: NWEndpoint, deviceID: UUID? = nil) {
        guard connectionPhase.canConnect else { return }
        expectedDeviceID = deviceID
        authenticatedDeviceID = nil
        onConnectionStatus?("Connecting to RelayMac…")

        let pairingSecret: Data
        do {
            guard let savedSecret = try deviceID.map({ try RelayDeviceIdentity.secret(for: $0) }) ?? pairingSecretProvider() else {
                onConnectionStatus?("Pair with RelayMac before connecting")
                return
            }
            pairingSecret = savedSecret
        } catch {
            onConnectionStatus?("Could not load the Relay pairing secret: \(error.localizedDescription)")
            return
        }

        let parameters: NWParameters
        do {
            parameters = try RelayTLSParameters.make(preSharedKey: pairingSecret)
        } catch {
            onConnectionStatus?("Could not configure secure Relay transport: \(error.localizedDescription)")
            return
        }

        connectionPhase = .connecting
        stopMediaReceiver()
        mediaPlayer.stop()
        listeningState.stop()
        publishListeningState()
        audioReceiver.resetForNewSession()
        finishMetricsRun()
        if let requestID = pendingAudioFormatRequestID {
            finishAudioFormatNegotiation(
                requestID: requestID,
                result: .failure(RelayTransportError.disconnected)
            )
        }
        connection?.cancel()
        streamDecoder = RelayStreamDecoder()
        nextControlSequence = 0
        pendingHelloRequestID = nil
        activeSessionID = nil
        peerAudioFormats = nil
        activeAudioFormat = nil
        activeAudioStreamRequestID = nil
        lastIOSSendAudioFormat = nil
        activeMacAudioFormat = nil
        activeMacAudioStreamRequestID = nil
        lastIOSReceiveAudioFormat = nil
        stopMediaReceiver()
        audioReceiver.resetForNewSession()
        onMacAudioStreamState?(false, nil)
        pendingAudioFormatRequestID = nil
        pendingAudioFormat = nil
        pendingAudioFormatCompletion = nil
        onPeerAudioFormats?(nil)
        pendingPings.removeAll()
        metricsContext = [:]

        let connection = NWConnection(to: endpoint, using: parameters)

        self.connection = connection
        startSecureHandshakeTimeout(for: connection)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.connection === connection else {
                return
            }

            print("Connection state:", state)

            switch state {
            case .ready:
                self.cancelSecureHandshakeTimeout()
                self.connectionPhase = .validating
                self.onConnectionStatus?("Transport connected · validating Relay session…")
                self.metrics.beginRun()
                self.metricsRunActive = true
                self.sendHello()
                self.startPingTimer(for: connection)
                self.receiveData(from: connection)
            case .waiting(let error):
                self.onConnectionStatus?("Waiting for network: \(error.localizedDescription)")
            case .failed(let error):
                if !self.metricsRunActive {
                    self.metrics.beginRun()
                    self.metricsRunActive = true
                }
                self.metrics.recordConnectionFailure()
                print("Connection failed:", error)
                self.handleDisconnect(
                    connection,
                    status: "Connection failed: \(error.localizedDescription)"
                )
            case .cancelled:
                self.handleDisconnect(connection)
            default:
                break
            }
        }

        connection.start(queue: .main)
    }

    /// Encodes a typed Relay packet, adds the TCP stream frame, and sends it.
    func send(_ packet: RelayPacket) {
        guard let connection else {
            print("No active connection")
            return
        }

        if packet.type == .audio {
            guard let activeAudioFormat,
                  activeAudioStreamRequestID != nil,
                  packet.payload.count > 0,
                  packet.payload.count % activeAudioFormat.bytesPerFrame == 0,
                  packet.payload.count <= activeAudioFormat.maximumPayloadBytes else {
                print("Refusing audio packet that does not match the negotiated format")
                return
            }
        }

        let encodedPacket = RelayPacketCodec.encode(packet)
        guard encodedPacket.count <= RelayFramer.maximumFrameSize else {
            print("Encoded Relay packet exceeds maximum frame size")
            return
        }

        let framedData = RelayFramer.frame(encodedPacket)
        connection.send(
            content: framedData,
            completion: .contentProcessed { [weak self] error in
                if let error {
                    self?.metrics.recordSendFailure()
                    print("Send error:", error)
                } else {
                    self?.metrics.recordSendCompleted(
                        type: packet.type,
                        payloadBytes: packet.payload.count,
                        encodedPacketBytes: encodedPacket.count,
                        framedBytes: framedData.count
                    )
                }
            }
        )
    }

    @discardableResult
    func exportMetricsReport() -> URL? {
        guard metricsRunActive else { return nil }
        return writeMetricsReport()
    }

    func setMetricsContext(_ context: [String: String]) {
        metricsContext = context
    }

    func applyControlPlayback(streamID: String?, playing: Bool) throws -> Bool {
        guard connectionPhase == .connected, let active = activeMacAudioStreamRequestID else { return false }
        guard streamID == active.uuidString else { throw RelayActivityControlError.streamUnavailable }
        if playing { resumeListening() } else { pauseListening() }
        if playing && listeningState.phase != .playing { throw RelayActivityControlError.audioUnavailable }
        return true
    }

    /// Called only after an explicit Start/Resume action, never on foreground entry.
    @discardableResult func requestMacSharing() -> Bool {
        guard connectionPhase == .connected, let activeSessionID,
              sharingStartRequestID == nil, !isReceivingMacAudio else { return false }
        let requestID = UUID()
        sharingStartRequestID = requestID
        sendControlMessage(RelayControlMessage(kind: .startSharing, requestID: requestID,
            deviceName: "RelayIOS", sessionID: activeSessionID))
        sharingStartTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(35)) } catch { return }
            guard let self, self.sharingStartRequestID == requestID, let connection = self.connection else { return }
            // Closing the session also cancels capture/negotiation on the Mac;
            // a delayed response must not start audio after the user gave up.
            self.handleDisconnect(connection, status: "Starting Mac audio timed out. Check capture permission on your Mac, then tap Resume.")
        }
        return true
    }

    private func finishSharingStart(error: String?) {
        guard sharingStartRequestID != nil else { return }
        sharingStartRequestID = nil
        sharingStartTimeout?.cancel(); sharingStartTimeout = nil
        onSharingStartResult?(error)
    }

    /// A stale Control Center tile must never disconnect a replacement session.
    func disconnect(sessionID: String) throws {
        guard connectionPhase == .connected, activeSessionID?.uuidString == sessionID else {
            throw RelayConnectionControlError.sessionUnavailable
        }
        disconnect()
    }

    private func publishConnectionControl() {
        let connected = connectionPhase == .connected
        lastConnectionControlUpdate = Date()
        RelayConnectionControlSnapshot(sessionID: connected ? activeSessionID?.uuidString : nil,
            peerName: connected ? peerDeviceName : nil, updatedAt: lastConnectionControlUpdate,
            streamID: connected ? activeMacAudioStreamRequestID?.uuidString : nil,
            playing: connected && listeningState.phase == .playing).write()
    }

    func disconnect() {
        guard let connection else { return }
        handleDisconnect(connection)
        connection.cancel()
    }

    func currentMetricsSnapshot() -> RelayMetricsSnapshot {
        metrics.snapshot()
    }

    func negotiateAudioFormat(
        _ format: RelayAudioFormat,
        completion: @escaping (Result<RelayAudioFormat, Error>) -> Void
    ) {
        guard connection != nil else {
            completion(.failure(RelayTransportError.notConnected))
            return
        }
        guard let peerAudioFormats,
              peerAudioFormats.contains(format),
              format.isValidForRelayV1 else {
            completion(.failure(RelayTransportError.unsupportedFormat))
            return
        }
        guard pendingAudioFormatRequestID == nil else {
            completion(.failure(RelayTransportError.negotiationInProgress))
            return
        }
        guard activeAudioStreamRequestID == nil else {
            completion(.failure(RelayTransportError.audioStreamAlreadyActive))
            return
        }

        let requestID = UUID()
        activeAudioFormat = nil
        activeAudioStreamRequestID = nil
        pendingAudioFormatRequestID = requestID
        pendingAudioFormat = format
        pendingAudioFormatCompletion = completion
        sendControlMessage(
            RelayControlMessage(
                kind: .audioFormatOffer,
                requestID: requestID,
                deviceName: "RelayIOS",
                audioFormat: format
            )
        )

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.pendingAudioFormatRequestID == requestID else { return }
            self.finishAudioFormatNegotiation(
                requestID: requestID,
                result: .failure(RelayTransportError.negotiationTimedOut)
            )
        }
    }

    /// Marks the negotiated source stream complete so the receiver can distinguish
    /// a normal end of file from playback starvation.
    func endAudioStream() {
        guard let requestID = activeAudioStreamRequestID,
              connection != nil else { return }
        sendControlMessage(
            RelayControlMessage(
                kind: .audioStreamEnded,
                requestID: requestID,
                deviceName: "RelayIOS"
            )
        )
        activeAudioStreamRequestID = nil
    }

    private func sendHello() {
        guard let connection else { return }
        advertisedCompactPCM = RelayCompactAudioSetting.enabled
        #if DEBUG
        advertisedChannelCopy = advertisedCompactPCM
        #endif
        let hello = RelayControlMessage(
            kind: .hello,
            deviceName: UIDevice.current.name,
            deviceID: RelayReceiverDiscovery.identity(),
            supportedAudioFormats: RelayAudioFormat.standardCapabilities,
            supportsMediaGrants: true,
            supportsCompactPCM: advertisedCompactPCM ? true : nil,
            supportsChannelCopy: advertisedChannelCopy ? true : nil
        )
        pendingHelloRequestID = hello.requestID
        sendControlMessage(hello)

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard let self,
                  let connection,
                  self.connection === connection,
                  self.pendingHelloRequestID == hello.requestID else { return }
            self.metrics.recordConnectionFailure()
            self.handleDisconnect(connection, status: "Relay session negotiation timed out")
            connection.cancel()
        }
    }

    private func sendControlMessage(_ message: RelayControlMessage) {
        do {
            let payload = try RelayControlCodec.encode(message)
            let packet = RelayPacket(
                type: .control,
                sequence: nextControlSequence,
                payload: payload
            )
            nextControlSequence &+= 1
            send(packet)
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
                self.handleDisconnect(
                    connection,
                    status: "Connection failed: \(error.localizedDescription)"
                )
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
        let began = DispatchTime.now().uptimeNanoseconds
        defer {
            metrics.recordTiming(.receiveProcessing,
                nanoseconds: DispatchTime.now().uptimeNanoseconds - began)
        }
        // TCP reads are arbitrary byte chunks. RelayStreamDecoder owns all outer-frame parsing.
        for encodedPacket in streamDecoder.append(data) {
            guard self.connection === connection else { return }
            guard let packet = RelayPacketCodec.decode(encodedPacket) else {
                metrics.recordPacketDecodeFailure()
                print("Failed to decode Relay packet")
                continue
            }

            metrics.recordPacketDecoded(type: packet.type, payloadBytes: packet.payload.count)

            switch packet.type {
            case .control:
                handleControlPacket(packet)
            case .audio:
                guard activeSessionID != nil else { continue }
                let began = DispatchTime.now().uptimeNanoseconds
                audioReceiver.receive(packet)
                metrics.recordTiming(.audioPlaybackEnqueue,
                    nanoseconds: DispatchTime.now().uptimeNanoseconds - began)
            }
        }
    }

    private func handleControlPacket(_ packet: RelayPacket) {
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
            if let connection {
                handleDisconnect(connection, status: "Relay versions are incompatible. Update Relay on both devices, then reconnect.")
            }
            return
        }

        guard activeSessionID != nil || message.kind == .hello || message.kind == .helloAck else { return }

        switch message.kind {
        case .startSharing: break // Only the Mac captures system audio.
        case .sharingStartResult:
            guard message.sessionID == activeSessionID,
                  message.requestID == sharingStartRequestID else { return }
            finishSharingStart(error: message.rejectionReason)
        case .listeningState:
            RelayActivityActions.handleRemoteRequest(streamID: message.requestID, paused: message.playbackPaused, activeStreamID: activeMacAudioStreamRequestID,
                acknowledge: { self.sendCurrentListeningState() })
        case .sourcePlaybackStatus:
            guard message.requestID == activeMacAudioStreamRequestID,
                  message.playbackPaused == (listeningState.phase == .paused) else { return }
            onSourcePlaybackStatus?(message.playbackStatus.map { String($0.prefix(300)) })
        case .hello:
            print("Received Hello Relay from:", message.deviceName ?? "unknown peer")
            sendControlMessage(
                RelayControlMessage(
                    kind: .helloAck,
                    requestID: message.requestID,
                    deviceName: "RelayIOS",
                    supportedAudioFormats: RelayAudioFormat.standardCapabilities
                )
            )

        case .helloAck:
            guard message.requestID == pendingHelloRequestID else {
                print("Ignoring unmatched Hello Relay acknowledgement")
                return
            }
            if let expectedDeviceID, message.deviceID != expectedDeviceID {
                if let connection { handleDisconnect(connection, status: "Mac identity did not match. Scan the code on your Mac again.") }
                return
            }
            authenticatedDeviceID = message.deviceID
            pendingHelloRequestID = nil
            activeSessionID = message.requestID
            peerDeviceName = String((message.deviceName ?? "Mac").prefix(100))
            peerAudioFormats = (message.supportedAudioFormats ?? []).filter(\.isValidForRelayV1)
            connectionPhase = .connected
            onPeerAudioFormats?(peerAudioFormats)
            onConnectionStatus?("Connected to \(message.deviceName ?? "RelayMac")")
            print("Hello Relay acknowledged by:", message.deviceName ?? "peer")

        case .audioFormatOffer:
            guard let format = message.audioFormat,
                  activeSessionID != nil,
                  activeMacAudioStreamRequestID == nil,
                  format.isValidForRelayV1,
                  peerAudioFormats?.contains(format) == true,
                  RelayAudioFormat.standardCapabilities.contains(format) else {
                sendControlMessage(
                    RelayControlMessage(
                        kind: .audioFormatRejected,
                        requestID: message.requestID,
                        deviceName: "RelayIOS",
                        audioFormat: message.audioFormat,
                        rejectionReason: "RelayIOS is not ready or does not support the offered format."
                    )
                )
                return
            }

            do {
                if let offer = message.mediaOffer {
                    guard offer.isCompatible(with: format, advertisedCompactPCM: advertisedCompactPCM,
                                             advertisedChannelCopy: advertisedChannelCopy),
                          let connection,
                          case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint else {
                        throw RelayTransportError.peerRejectedFormat("Invalid audio endpoint or stream key.")
                    }
                    let receiver = try RelayDatagramReceiver(host: host, port: offer.port, key: offer.key,
                        streamID: message.requestID, format: format, metrics: metrics,
                        usesMediaGrants: offer.usesMediaGrants == true, priority: .preferred,
                        compact16: offer.usesCompactPCM == true, channelCopy: offer.usesChannelCopy == true)
                    try mediaPlayer.start(format: format, priority: receiver.playbackPriority,
                                          streamID: message.requestID)
                    mediaReceiver = receiver
                    activeMacAudioFormat = format
                    activeMacAudioStreamRequestID = message.requestID
                    listeningState.start()
                    lastIOSReceiveAudioFormat = format
                    metricsContext["mediaTransport"] = "DTLS 1.2 PSK / UDP, adaptive receiver deadline"
                    metricsContext["mediaServiceClass"] = String(describing: RelayDTLSParameters.mediaServiceClass)
                    metricsContext["playbackImplementation"] = "AVAudioSourceNode / bounded SPSC PCM ring"
                    receiver.start(onReady: { [weak self] in
                        DispatchQueue.main.async {
                            guard let self, self.activeMacAudioStreamRequestID == message.requestID else { return }
                            self.sendControlMessage(RelayControlMessage(kind: .audioFormatAccepted,
                                requestID: message.requestID, deviceName: "RelayIOS", audioFormat: format))
                            self.onMacAudioStreamState?(true, format)
                            self.publishListeningState()
                            if self.listeningState.phase == .paused { self.sendCurrentListeningState() }
                        }
                    }, onOutput: { [player = self.mediaPlayer] output in
                        player.enqueue(output)
                    }, onRepair: { [player = self.mediaPlayer] packet, expiry in
                        player.offerRepair(packet, validThrough: expiry)
                    }, onDiscontinuity: { [player = self.mediaPlayer] in
                        player.discardBufferedAudio()
                    }, onFailure: { [weak self] error in
                        DispatchQueue.main.async {
                            guard let self, self.activeMacAudioStreamRequestID == message.requestID,
                                  self.connection != nil else { return }
                            // DTLS may close before the TLS stream-end arrives.
                            // A media association ending does not end the paired session.
                            print("Media connection ended:", error)
                            self.recordNetworkTermination(kind: "media", detail: error)
                            self.endMacAudioStream(requestID: message.requestID, notifyPeer: true)
                        }
                    })
                    return
                }
                try audioReceiver.beginStream(format: format)
                activeMacAudioFormat = format
                activeMacAudioStreamRequestID = message.requestID
                lastIOSReceiveAudioFormat = format
                sendControlMessage(
                    RelayControlMessage(
                        kind: .audioFormatAccepted,
                        requestID: message.requestID,
                        deviceName: "RelayIOS",
                        audioFormat: format
                    )
                )
                onMacAudioStreamState?(true, format)
                print("Accepted Mac audio stream:", format.description)
            } catch {
                stopMediaReceiver()
                mediaPlayer.stop()
                activeMacAudioFormat = nil; activeMacAudioStreamRequestID = nil
                listeningState.stop()
                publishListeningState()
                sendControlMessage(
                    RelayControlMessage(
                        kind: .audioFormatRejected,
                        requestID: message.requestID,
                        deviceName: "RelayIOS",
                        audioFormat: format,
                        rejectionReason: error.localizedDescription
                    )
                )
            }

        case .audioFormatAccepted:
            guard let format = message.audioFormat,
                  message.requestID == pendingAudioFormatRequestID,
                  format == pendingAudioFormat else {
                print("Ignoring unmatched audio format acceptance")
                return
            }
            activeAudioFormat = format
            activeAudioStreamRequestID = message.requestID
            lastIOSSendAudioFormat = format
            finishAudioFormatNegotiation(requestID: message.requestID, result: .success(format))

        case .audioFormatRejected:
            guard message.requestID == pendingAudioFormatRequestID else {
                print("Ignoring unmatched audio format rejection")
                return
            }
            finishAudioFormatNegotiation(
                requestID: message.requestID,
                result: .failure(RelayTransportError.peerRejectedFormat(message.rejectionReason))
            )

        case .audioStreamEnded:
            guard activeMacAudioStreamRequestID == message.requestID,
                  activeMacAudioFormat != nil else {
                print("Ignoring unmatched or stale Mac audio-stream end")
                return
            }
            endMacAudioStream(requestID: message.requestID, notifyPeer: false)

        case .ping:
            sendControlMessage(
                RelayControlMessage(
                    kind: .pong,
                    requestID: message.requestID,
                    deviceName: "RelayIOS"
                )
            )

        case .pong:
            guard let startedAt = pendingPings.removeValue(forKey: message.requestID) else {
                print("Ignoring unmatched Relay pong:", message.requestID)
                return
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= startedAt {
                if Date().timeIntervalSince(lastConnectionControlUpdate) >= 30 {
                publishConnectionControl()
            }
            metrics.recordRoundTripTime(nanoseconds: now - startedAt)
            }
        }
    }

    private func stopMediaReceiver() {
        guard let mediaReceiver else { return }
        // Drain queued callbacks before snapshotting the final stream counters.
        mediaReceiver.stop()
        metricsContext.merge(mediaReceiver.diagnosticContext()) { _, newValue in newValue }
        self.mediaReceiver = nil
    }

    private func endMacAudioStream(requestID: UUID, notifyPeer: Bool) {
        guard activeMacAudioStreamRequestID == requestID else { return }
        // Invalidate first so already-queued DTLS callbacks cannot end a later stream.
        activeMacAudioStreamRequestID = nil
        activeMacAudioFormat = nil
        listeningState.stop()
        publishListeningState()
        if mediaReceiver != nil {
            stopMediaReceiver()
            mediaPlayer.stop()
        } else { audioReceiver.endStream() }
        onMacAudioStreamState?(false, nil)
        if notifyPeer {
            sendControlMessage(RelayControlMessage(kind: .audioStreamEnded,
                requestID: requestID, deviceName: "RelayIOS"))
        }
        if metricsRunActive { _ = writeMetricsReport() }
    }

    private func startPingTimer(for connection: NWConnection) {
        stopPingTimer()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection else { return }
            self.sendPing()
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
                status: "Secure connection timed out. Check the pairing code and Mac availability."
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

    private func sendPing() {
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
        let ping = RelayControlMessage(kind: .ping, deviceName: "RelayIOS")
        pendingPings[ping.requestID] = now
        sendControlMessage(ping)
    }

    private func stopPingTimer() {
        pingTimer?.setEventHandler {}
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func finishMetricsRun() {
        stopPingTimer()
        pendingPings.removeAll()
        guard metricsRunActive else { return }
        metricsRunActive = false

        _ = writeMetricsReport()
    }

    private func writeMetricsReport() -> URL? {
        var context = [
            "implementationID": RelayBuildIdentity.current,
            "transport": "Network.framework TLS 1.2 PSK over TCP",
            "networkServiceClass": connection.map { String(describing: $0.parameters.serviceClass) } ?? "disconnected",
            "endpoint": "iOS peer",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "appBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "audioFormat": "send: \(lastIOSSendAudioFormat?.description ?? "not negotiated"); receive: \(lastIOSReceiveAudioFormat?.description ?? "not negotiated")",
            "iosSendAudioFormat": lastIOSSendAudioFormat?.description ?? "not negotiated",
            "iosReceiveAudioFormat": lastIOSReceiveAudioFormat?.description ?? "not negotiated"
        ]
        if let activeSessionID {
            context["peerSessionID"] = activeSessionID.uuidString
        }
        context.merge(metricsContext) { _, newValue in newValue }
        if let mediaReceiver { context.merge(mediaReceiver.diagnosticContext()) { _, newValue in newValue } }
        if metricsContext["playbackImplementation"] != nil {
            context.merge(mediaPlayer.diagnosticContext()) { _, newValue in newValue }
        }
        let report = metrics.makeReport(context: context)
        let snapshot = report.snapshot
        let filename = "relay-metrics-ios-\(snapshot.runID.uuidString).json"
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

    private func handleDisconnect(_ connection: NWConnection, status: String = "Disconnected") {
        guard self.connection === connection else { return }
        recordNetworkTermination(kind: "control", detail: status)
        cancelSecureHandshakeTimeout()
        stopMediaReceiver()
        mediaPlayer.stop()
        listeningState.stop()
        publishListeningState()
        audioReceiver.resetForNewSession()
        finishMetricsRun()
        self.connection = nil
        connection.cancel()
        self.streamDecoder = RelayStreamDecoder()
        self.nextControlSequence = 0
        self.pendingHelloRequestID = nil
        self.activeSessionID = nil
        self.peerAudioFormats = nil
        self.activeAudioFormat = nil
        self.activeAudioStreamRequestID = nil
        self.lastIOSSendAudioFormat = nil
        self.activeMacAudioFormat = nil
        self.activeMacAudioStreamRequestID = nil
        self.lastIOSReceiveAudioFormat = nil
        self.onMacAudioStreamState?(false, nil)
        self.onPeerAudioFormats?(nil)
        if let requestID = pendingAudioFormatRequestID {
            finishAudioFormatNegotiation(
                requestID: requestID,
                result: .failure(RelayTransportError.disconnected)
            )
        }
        onConnectionStatus?(status)
        connectionPhase = .disconnected
        finishSharingStart(error: status)
    }

    private func recordNetworkTermination(kind: String, detail: String) {
        metricsContext["networkTerminationKind"] = kind
        metricsContext["networkTerminationDetail"] = detail
        metricsContext["listeningPhaseAtNetworkTermination"] = listeningState.phase.rawValue
        metricsContext["listeningPauseReasonAtNetworkTermination"] = listeningState.reason?.rawValue ?? "none"
        switch UIApplication.shared.applicationState {
        case .active: metricsContext["applicationStateAtNetworkTermination"] = "active"
        case .inactive: metricsContext["applicationStateAtNetworkTermination"] = "inactive"
        case .background: metricsContext["applicationStateAtNetworkTermination"] = "background"
        @unknown default: metricsContext["applicationStateAtNetworkTermination"] = "unknown"
        }
        metricsContext["interruptionActiveAtNetworkTermination"] = String(listeningState.interruptionActive)
    }

    private func finishAudioFormatNegotiation(
        requestID: UUID,
        result: Result<RelayAudioFormat, Error>
    ) {
        guard pendingAudioFormatRequestID == requestID else { return }
        let completion = pendingAudioFormatCompletion
        pendingAudioFormatRequestID = nil
        pendingAudioFormat = nil
        pendingAudioFormatCompletion = nil
        completion?(result)
    }

}

private enum RelayTransportError: LocalizedError {
    case notConnected
    case disconnected
    case unsupportedFormat
    case negotiationInProgress
    case audioStreamAlreadyActive
    case negotiationTimedOut
    case peerRejectedFormat(String?)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Connect to RelayMac before starting an audio source."
        case .disconnected:
            "The Relay connection closed during audio format negotiation."
        case .unsupportedFormat:
            "RelayMac did not advertise the requested audio format."
        case .negotiationInProgress:
            "An audio format negotiation is already in progress."
        case .audioStreamAlreadyActive:
            "Stop the current iPhone-to-Mac audio stream before starting another."
        case .negotiationTimedOut:
            "RelayMac did not respond to the audio format offer within five seconds."
        case .peerRejectedFormat(let reason):
            reason ?? "RelayMac rejected the requested audio format."
        }
    }
}
