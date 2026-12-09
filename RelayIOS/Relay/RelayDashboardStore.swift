import SwiftUI
import Combine
import Network
import AVFoundation
import UIKit
import RelayCore
import RelaySecurity

@MainActor final class RelayDashboardStore: ObservableObject {
    /// One app-owned state source also exists when an audio intent runs without a scene.
    static let shared = RelayDashboardStore()
    private struct ControlResume {
        let id: UUID
        let deviceID: UUID?
        let continuation: CheckedContinuation<Void, Error>
        var timeout: Task<Void, Never>?
        var backgroundTask: UIBackgroundTaskIdentifier = .invalid
        var mediaReady = false
        var acknowledged = false
    }
    private var controlResume: ControlResume?
    var isControlResumePending: Bool { controlResume != nil }

    enum ConnectionState { case disconnected, discovering, available, connecting, connected, disconnecting, reconnecting, unavailable, error }
    enum SharingState { case idle, sharing, paused }
    struct Device: Identifiable, Codable, Equatable {
        var id: UUID
        var name: String
        var trusted: Bool = false
        var service: String { "Relay-" + id.uuidString }
    }
    @Published private(set) var connection: ConnectionState = .disconnected
    @Published private(set) var sharing: SharingState = .idle
    @Published private(set) var devices: [Device] = []
    @Published private(set) var peers: [RelayDiscoveredPeer] = []
    @Published private(set) var selected: Device?
    @Published private(set) var message = "Pair your Mac to get started."
    @Published private(set) var sourceStatus: String?
    @Published private(set) var activityStatus: String?
    @Published private(set) var suggestions: [Device] = []
    @Published var showQuickConnect = false
    @Published var showScanner = false
    @Published var pairingText = ""
    @Published var pairingMessage = "Open Relay on your Mac and choose Pair an iPhone."
    @Published var reportURL: URL?
    @Published var developerSource = 0
    @Published var importedURL: URL?
    @Published private(set) var developerRunning = false
    @Published private(set) var developerBusy = false
    @Published private(set) var canResume = false
    @Published private(set) var connectionError: String?
    @Published private(set) var listeningDetail: String?
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private let transport: RelayTransport
    private let endpointForDevice: @MainActor (Device) -> NWEndpoint
    private let browser = RelayPeerBrowser()
    private var receiverAvailability: RelayReceiverInvitationServer?
    private let engine = RelayAudioEngine()
    private var formats: [RelayAudioFormat]?
    private let defaults: UserDefaults
    private var history: RelayDeviceHistoryStore
    private var foreground = false
    private var observers: [NSObjectProtocol] = []
    private var cooldown: [UUID: Date] = [:]
    private var popupAfter: Date
    private var manualDisconnect = false
    private var attemptRecorded = false
    private var pairingTimeout: Task<Void, Never>?
    private var pendingPair: UUID?
    @Published private(set) var startingSharing = false
    private var resumeAfterConnect: UUID?
    var previousDevice: Device? {
        guard let saved = defaults.string(forKey: "relay.previousMac.v1"),
              let device = devices.first(where: { $0.id.uuidString == saved && $0.trusted }),
              (try? RelayDeviceIdentity.secret(for: device.id)) != nil else { return nil }
        return device
    }
    @Published private(set) var legacy = false
    // A stored legacy secret has no device identity. Only a freshly entered
    // manual code authorizes one explicit selection of an unidentified peer.
    private var legacySelectionPending = false
    private var developerGeneration = UUID()
    var pairingInProgress: Bool { pendingPair != nil }
    var busy: Bool { connection == .connecting || connection == .reconnecting || connection == .disconnecting }
    var connected: Bool { connection == .connected }
    var canRunDeveloper: Bool { connected && formats != nil && !developerBusy }
    var eligibleCount: Int { devices.filter { eligible($0) }.count }
    var preferredID: String? { history.preferredID }
    /// Dashboard copy follows semantic state, not every browser/transport log.
    /// Keep raw `message` available in diagnostics and pairing recovery.
    var statusDetail: String {
        if startingSharing { return "Starting audio on your Mac…" }
        if busy { return "Establishing a secure connection…" }
        if connected {
            if let listeningDetail { return listeningDetail }
            switch sharing {
            case .idle: return "Ready. Tap Start listening, or share audio from your Mac."
            case .sharing: return "Use your iPhone volume buttons. Your Mac is muted while sharing."
            case .paused: return "Resume returns to live audio. Your Mac stays muted."
            }
        }
        if connection == .unavailable { return "Discovery is unavailable. Check Wi-Fi and Local Network access in Settings." }
        return "Choose a nearby Mac, or tap + to pair one."
    }
    var title: String {
        if startingSharing { return "Starting audio on your Mac…" }
        if busy { return "Connecting to \(selected?.name ?? "Mac")" }
        if connected {
            switch sharing {
            case .sharing: return "Listening to \(selected?.name ?? "your Mac")"
            case .paused: return "Listening paused"
            case .idle: return "Connected to \(selected?.name ?? "your Mac")"
            }
        }
        return "Not connected"
    }
    init(transport: RelayTransport? = nil, defaults: UserDefaults = .standard,
         endpointForDevice: @escaping @MainActor (Device) -> NWEndpoint = {
             .service(name: $0.service, type: RelayPeerBrowser.serviceType, domain: "local.", interface: nil)
         }) {
        let transport = transport ?? RelayTransport.shared
        self.transport = transport; self.defaults = defaults
        self.endpointForDevice = endpointForDevice
        history = RelayDeviceHistoryStore(data: defaults.data(forKey: "relay.deviceHistory.v1"), save: { defaults.set($0, forKey: "relay.deviceHistory.v1") })
        popupAfter = defaults.object(forKey: "relay.suggestionsAfter.v1") as? Date ?? .distantPast
        if let data = defaults.data(forKey: "relay.devices.v2"), data.count < 100_000,
           let saved = try? JSONDecoder().decode([Device].self, from: data) {
            var seen = Set<UUID>()
            devices = Array(saved.filter { !$0.name.isEmpty && $0.name.utf8.count <= 200 && seen.insert($0.id).inserted }.prefix(64))
        }
        legacy = (try? RelayPairingSecretStore.load(for: .iosPeer)) != nil
        browser.onState = { [weak self] text, active in
            guard let self, !self.connected, !self.busy else { return }
            self.message = text
            self.connection = active ? (self.peers.isEmpty ? .discovering : .available) : .unavailable
        }
        browser.onPeers = { [weak self] peers in
            guard let self else { return }
            self.peers = peers
            self.rank()
            if !self.busy && !self.connected { self.connection = peers.isEmpty ? .discovering : .available }
            if let id = self.pendingPair, let device = self.devices.first(where: { $0.id == id }), self.available(device), !self.busy, !self.connected { self.connect(device) }
            self.offerSuggestions()
        }
        transport.onConnectionStatus = { [weak self] text in
            self?.message = text
            if self?.showScanner == true { self?.pairingMessage = text }
            if self?.connection == .error { self?.connectionError = text }
        }
        transport.onConnectionPhase = { [weak self] phase in self?.received(phase) }
        transport.onPeerAudioFormats = { [weak self] in self?.formats = $0 }
        transport.onMacAudioStreamState = { [weak self] active, _ in
            guard let self else { return }
            if active {
                self.controlResume?.mediaReady = true
                self.completeControlResumeIfReady()
            } else {
                if self.controlResume?.mediaReady == true {
                    self.finishControlResume(.failure(RelayControlResumeError.failed("Audio stopped before listening could start.")), disconnect: true)
                }
                self.sharing = .idle; self.listeningDetail = nil
            }
        }
        transport.onListeningState = { [weak self] state, error in
            guard let self else { return }
            self.sharing = self.connected ? (state.phase == .playing ? .sharing : state.phase == .paused ? .paused : .idle) : .idle
            self.canResume = state.canResume
            if let error {
                self.finishControlResume(.failure(RelayControlResumeError.failed(error)), disconnect: true)
            } else if state.phase == .paused {
                self.finishControlResume(.failure(RelayControlResumeError.failed("Audio was interrupted. Tap Resume when ready.")), disconnect: true)
            } else { self.completeControlResumeIfReady() }
            self.listeningDetail = self.connected ? error : nil
            if self.connected && state.reason == .interruption && error == nil {
                self.listeningDetail = "Paused for a call or other audio. Resume when ready."
            }
            if let error { self.message = error }
            else if let reason = state.reason {
                self.message = reason == .interruption ? "Paused for a call or other audio. Resume when ready." : "Resume returns to live audio. Your Mac stays muted."
            } else { self.message = self.sharing == .sharing ? "Use your iPhone volume buttons. Your Mac is muted while sharing." : "Ready. Choose Share Mac Audio on your Mac." }
        }
        transport.onSharingStartResult = { [weak self] error in
            guard let self else { return }
            self.startingSharing = error == nil && self.controlResume != nil
            if let error {
                self.connectionError = error; self.message = error
                self.finishControlResume(.failure(RelayControlResumeError.failed(error)), disconnect: true)
            } else {
                self.controlResume?.acknowledged = true
                self.completeControlResumeIfReady()
            }
        }
        transport.onSourcePlaybackStatus = { [weak self] in self?.sourceStatus = $0 }
        transport.onLiveActivityStatus = { [weak self] in self?.activityStatus = $0 }
        observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.stopDeveloper() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt, raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.stopDeveloper() }
        })
    }
    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        pairingTimeout?.cancel()
    }
    var metricsSummary: String {
        let snapshot = transport.currentMetricsSnapshot()
        return "\(snapshot.counters.sentAudioPackets) packets sent · \(snapshot.counters.receivedAudioPackets) received · \(snapshot.counters.playbackBuffer?.underruns ?? 0) playback underruns"
    }
    func setForeground(_ active: Bool) {
        foreground = active
        if active { transport.applicationBecameActive(); if !connected && !busy { browser.startBrowsing() } }
        else {
            legacySelectionPending = false
            showQuickConnect = false; showScanner = false; pendingPair = nil; pairingTimeout?.cancel()
            browser.stopBrowsing()
            // Backgrounding is not a disconnect intent. Preserve established
            // idle, paused and playing sessions. A bounded, explicit audio intent
            // may finish its own connection without requiring a visible scene.
            if !connected && controlResume == nil { disconnect() }
        }
        updateReceiverAvailability()
    }
    private func updateReceiverAvailability() {
        guard foreground, !connected, !busy else {
            receiverAvailability?.stop(); receiverAvailability = nil; return
        }
        guard receiverAvailability == nil else { return }
        let keys = Dictionary(uniqueKeysWithValues: devices.filter(\.trusted).compactMap { device -> (UUID, Data)? in
            guard let key = try? RelayDeviceIdentity.secret(for: device.id) else { return nil }
            return (device.id, key)
        })
        guard !keys.isEmpty else { return }
        let availability = RelayReceiverInvitationServer(receiverID: RelayReceiverDiscovery.identity(),
            name: UIDevice.current.name, keys: keys, canAccept: { [weak self] host in
                guard let self else { return false }
                return self.foreground && !self.connected && !self.busy && self.devices.contains { $0.id == host && $0.trusted }
            }, accepted: { [weak self] host in
                guard let self, self.foreground, !self.connected, !self.busy,
                      let device = self.devices.first(where: { $0.id == host && $0.trusted }) else { return }
                self.resumeAfterConnect = nil // A Mac connection request does not authorize audio.
                self.beginConnection(device)
            })
        availability.onFailure = { [weak self] in
            self?.receiverAvailability = nil
            self?.message = "iPhone availability could not be advertised. Reopen Relay to retry."
        }
        do { try availability.start(); receiverAvailability = availability }
        catch { message = "iPhone availability could not be advertised. Reopen Relay to retry." }
    }
    func available(_ device: Device) -> Bool { peers.contains { $0.name == device.service } }
    func eligible(_ device: Device) -> Bool {
        available(device) && device.trusted && (try? RelayDeviceIdentity.secret(for: device.id)) != nil && (cooldown[device.id] ?? .distantPast) <= Date()
    }
    private func rank() {
        let policy = RelayDeviceRanking()
        let input = devices.map { RelayDeviceRanking.Device(id: $0.id.uuidString, available: available($0), trusted: $0.trusted,
            pinned: history.preferredID == $0.id.uuidString, cooldownUntil: cooldown[$0.id], history: history.records[$0.id.uuidString] ?? .init()) }
        let order = policy.ordered(input, now: Date(), previous: devices.map { $0.id.uuidString }, freeze: showQuickConnect || busy).map(\.id)
        let values = Dictionary(uniqueKeysWithValues: devices.map { ($0.id.uuidString, $0) })
        devices = order.compactMap { values[$0] }
    }
    private func offerSuggestions() {
        guard foreground, !connected, !busy, !showScanner, !showQuickConnect, pendingPair == nil,
              Date() >= popupAfter else { return }
        suggestions = Array(devices.filter { eligible($0) }.prefix(2))
        showQuickConnect = !suggestions.isEmpty
    }
    func dismissSuggestions() {
        popupAfter = Date().addingTimeInterval(600)
        defaults.set(popupAfter, forKey: "relay.suggestionsAfter.v1")
        showQuickConnect = false
        rank()
    }
    func connect(_ device: Device) {
        guard !connected, !busy, available(device) else { return }
        resumeAfterConnect = nil
        beginConnection(device)
    }
    private func beginConnection(_ device: Device) {
        receiverAvailability?.stop(); receiverAvailability = nil
        selected = device; manualDisconnect = false; attemptRecorded = false
        connectionError = nil
        connection = .connecting
        transport.connect(to: endpointForDevice(device), deviceID: device.id)
        if transport.connectionPhase == .disconnected { connection = .error; connectionError = message; failedAttempt() }
    }
    func connectLegacy(_ peer: RelayDiscoveredPeer) {
        guard !connected, !busy else { return }
        guard legacy, legacySelectionPending else {
            openScanner()
            pairingMessage = "Scan this Mac’s QR code, or enter its pairing code manually."
            return
        }
        legacySelectionPending = false
        selected = nil; manualDisconnect = false; attemptRecorded = false; connectionError = nil; connection = .connecting
        transport.connect(to: peer.endpoint)
        if transport.connectionPhase == .disconnected { connection = .error; connectionError = message }
    }
    private func received(_ phase: RelayConnectionPhase) {
        switch phase {
        case .connecting, .validating: connection = .connecting
        case .connected:
            connection = .connected; sharing = .idle; listeningDetail = nil
            if var device = selected, transport.authenticatedDeviceID == device.id {
                device.trusted = true; selected = device
                defaults.set(device.id.uuidString, forKey: "relay.previousMac.v1")
                if let index = devices.firstIndex(where: { $0.id == device.id }) { devices[index] = device }
                _ = history.record(id: device.id.uuidString, success: true, explicitSelection: true)
                attemptRecorded = true; cooldown[device.id] = nil; persistDevices()
            }
            pendingPair = nil; pairingTimeout?.cancel(); showScanner = false
            showQuickConnect = false; dismissSuggestions(); browser.stopBrowsing()
            message = "Ready. Choose Share Mac Audio on your Mac."
            UIAccessibility.post(notification: .announcement, argument: title)
            let requestedDevice = resumeAfterConnect
            resumeAfterConnect = nil
            if let requestedDevice, requestedDevice == transport.authenticatedDeviceID,
               selected?.id == requestedDevice { startListening() }
        case .disconnected:
            finishControlResume(.failure(RelayControlResumeError.failed(message)))
            resumeAfterConnect = nil; startingSharing = false
            let failed = busy && !manualDisconnect
            if !manualDisconnect { failedAttempt() }
            connection = failed ? .error : .disconnected; sharing = .idle; sourceStatus = nil; listeningDetail = nil
            if failed { connectionError = message; pairingMessage = message }
            stopDeveloper(); pendingPair = nil; pairingTimeout?.cancel()
            if foreground { browser.startBrowsing() }
        }
        updateReceiverAvailability()
    }
    private func failedAttempt() {
        if let device = selected, !attemptRecorded {
            _ = history.record(id: device.id.uuidString, success: false, explicitSelection: true)
            cooldown[device.id] = Date().addingTimeInterval(30); attemptRecorded = true
        }
    }
    func disconnect() {
        finishControlResume(.failure(CancellationError()))
        resumeAfterConnect = nil; startingSharing = false
        manualDisconnect = true; pendingPair = nil; pairingTimeout?.cancel()
        stopDeveloper(); transport.disconnect(); connection = .disconnected; sharing = .idle
        dismissSuggestions()
        if foreground { browser.startBrowsing() }
    }
    func forgetLegacyPairing() {
        do {
            try RelayPairingSecretStore.delete(for: .iosPeer)
            if selected == nil { disconnect() }
            legacy = false
            legacySelectionPending = false
            defaults.removeObject(forKey: "relay.lastAuthenticatedMac.v1")
        } catch { message = "Could not remove legacy pairing. Unlock your iPhone and try again." }
    }
    /// One explicit action reconnects only the last authenticated identity.
    /// Resolving its Bonjour service does not require a stale cached discovery row.
    func resumePrevious() {
        guard foreground, !busy, !startingSharing else { return }
        if connected {
            if sharing == .paused { transport.resumeListening() }
            else if sharing == .idle { startListening() }
            return
        }
        guard let device = previousDevice else {
            connectionError = "Choose and connect to a paired Mac first."; return
        }
        showQuickConnect = false; showScanner = false
        resumeAfterConnect = device.id
        beginConnection(device)
        if connection == .error { resumeAfterConnect = nil }
    }
    /// One explicit Control Center action; no view or foreground discovery needed.
    /// Keep the intent alive through authenticated connection and actual media readiness.
    func resumeFromControl(timeout: Duration = .seconds(25)) async throws {
        try Task.checkCancellation()
        guard !busy, !startingSharing, controlResume == nil else { throw RelayControlResumeError.busy }
        if connected && sharing == .sharing { return }
        if connected && sharing == .paused {
            transport.resumeListening()
            guard sharing == .sharing else { throw RelayActivityControlError.audioUnavailable }
            return
        }
        let device: Device?
        if connected { device = selected }
        else {
            guard let saved = defaults.string(forKey: "relay.previousMac.v1"),
                  let previous = devices.first(where: { $0.id.uuidString == saved && $0.trusted }) else {
                throw RelayControlResumeError.noPreviousDevice
            }
            do {
                guard try RelayDeviceIdentity.secret(for: previous.id) != nil else {
                    throw RelayControlResumeError.noPreviousDevice
                }
            } catch let error as RelayControlResumeError { throw error }
            catch { throw RelayControlResumeError.credentialsUnavailable }
            device = previous
        }
        let requestID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                controlResume = ControlResume(id: requestID,
                    deviceID: connected ? transport.authenticatedDeviceID : device?.id, continuation: continuation)
                controlResume?.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Relay explicit playback") { [weak self] in
                    Task { @MainActor in
                        self?.finishControlResume(.failure(RelayControlResumeError.timedOut), requestID: requestID, disconnect: true)
                    }
                }
                controlResume?.timeout = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.finishControlResume(.failure(RelayControlResumeError.timedOut), requestID: requestID, disconnect: true)
                }
                showQuickConnect = false; showScanner = false
                if connected { startListening() }
                else if let device {
                    resumeAfterConnect = device.id
                    beginConnection(device)
                    if connection == .error {
                        finishControlResume(.failure(RelayControlResumeError.failed(message)), requestID: requestID, disconnect: true)
                    }
                }
            }
        } onCancel: { [self] in
            Task { @MainActor in
                finishControlResume(.failure(CancellationError()), requestID: requestID, disconnect: true)
            }
        }
    }

    private func completeControlResumeIfReady() {
        guard let operation = controlResume, operation.acknowledged, operation.mediaReady,
              connected, sharing == .sharing, transport.authenticatedDeviceID == operation.deviceID else { return }
        finishControlResume(.success(()))
    }

    private func finishControlResume(_ result: Result<Void, Error>, requestID: UUID? = nil, disconnect: Bool = false) {
        guard let operation = controlResume, requestID == nil || requestID == operation.id else { return }
        // Invalidate before transport teardown invokes the same state callbacks.
        controlResume = nil
        operation.timeout?.cancel()
        resumeAfterConnect = nil
        startingSharing = false
        if case .failure(let error) = result {
            if disconnect { self.disconnect() }
            connectionError = error.localizedDescription; message = error.localizedDescription
        }
        if operation.backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(operation.backgroundTask) }
        operation.continuation.resume(with: result)
    }

    func startListening() {
        guard connected, sharing == .idle, !startingSharing else { return }
        connectionError = nil
        startingSharing = transport.requestMacSharing()
        if !startingSharing {
            connectionError = "Could not request Mac audio. Disconnect, then tap Resume."
            finishControlResume(.failure(RelayControlResumeError.failed(connectionError!)), disconnect: true)
        }
    }
    func pauseResume() { if sharing == .sharing { transport.pauseListening() } else if connected && sharing == .paused { transport.resumeListening() } }
    func refresh() { guard foreground, !connected, !busy else { return }; browser.stopBrowsing(); browser.startBrowsing() }
    func prefer(_ device: Device) { _ = history.prefer(history.preferredID == device.id.uuidString ? nil : device.id.uuidString); rank() }
    func forget(_ device: Device) {
        do {
            try RelayDeviceIdentity.forget(device.id)
            if selected?.id == device.id { disconnect(); selected = nil }
            if defaults.string(forKey: "relay.previousMac.v1") == device.id.uuidString {
                defaults.removeObject(forKey: "relay.previousMac.v1")
            }
            devices.removeAll { $0.id == device.id }; _ = history.forget(device.id.uuidString)
            persistDevices(); suggestions.removeAll { $0.id == device.id }
            receiverAvailability?.stop(); receiverAvailability = nil; updateReceiverAvailability()
        } catch { message = "Could not remove pairing. Unlock your iPhone and try again." }
    }
    private func persistDevices() {
        if let data = try? JSONEncoder().encode(devices) { defaults.set(data, forKey: "relay.devices.v2") }
    }
    func openScanner() {
        guard !connected, !busy else { message = "Disconnect before pairing another Mac."; return }
        legacySelectionPending = false
        dismissSuggestions(); pairingMessage = "Open Relay on your Mac and choose Pair an iPhone."; showScanner = true
    }
    func cancelScanner() { pendingPair = nil; pairingTimeout?.cancel(); if busy { disconnect() }; showScanner = false; pairingText = "" }
    func acceptCode(_ value: String) {
        guard pendingPair == nil, !busy, !connected else { return }
        if let identity = RelayPairingIdentity.parse(value) {
            guard devices.count < 64 || devices.contains(where: { $0.id == identity.id }) else { pairingMessage = "Remove an old device before adding another."; return }
            do {
                try RelayDeviceIdentity.save(identity.secret, for: identity.id)
                let device = Device(id: identity.id, name: identity.name)
                if let index = devices.firstIndex(where: { $0.id == identity.id }) { devices[index] = device }
                else { devices.append(device) }
                persistDevices(); pendingPair = device.id; pairingText = ""
                pairingMessage = "Code saved. Finding and authenticating \(device.name)…"
                pairingTimeout?.cancel()
                pairingTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled, let self, self.pendingPair != nil else { return }
                    if self.busy { self.disconnect() }
                    self.pendingPair = nil
                    self.pairingMessage = "Mac not available. Keep Relay open on the same local network, then connect from Devices."
                }
                if available(device) { connect(device) } else { refresh() }
            } catch { pairingMessage = "Could not save pairing. Unlock your iPhone and try again." }
        } else if let secret = RelayPairingSecretStore.parsePairingInput(value) {
            do {
                try RelayPairingSecretStore.store(secret, for: .iosPeer)
                legacy = true; legacySelectionPending = true; pairingText = ""; showScanner = false
                message = "Legacy code saved. Select your Mac below; scan an updated QR for recognized-device suggestions."
            } catch { pairingMessage = "Could not save pairing. Unlock your iPhone and retry." }
        } else { pairingMessage = "Unsupported or invalid Relay QR. Scan the code inside Relay on your Mac." }
    }
    func scannerFailed(_ text: String) { pairingMessage = text }
    func saveReport() { reportURL = transport.exportMetricsReport(); if reportURL == nil { message = "Connect before saving a report." } }
    func stopDeveloper() { developerGeneration = UUID(); engine.stop(); transport.endAudioStream(); developerRunning = false; developerBusy = false }
    func startDeveloper() {
        guard canRunDeveloper, let formats else { return }
        let source: RelayAudioSource
        switch developerSource {
        case 0: source = MicrophoneAudioSource()
        case 1: source = GeneratedToneAudioSource()
        case 2, 3:
            let name = developerSource == 2 ? "relay-mono-440hz-48khz-5s" : "relay-stereo-left-440hz-right-880hz-48khz-5s"
            guard let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "AudioFixtures") ?? Bundle.main.url(forResource: name, withExtension: "wav") else { message = "Fixture missing."; return }
            source = PCMFileAudioSource(url: url)
        default: guard let importedURL else { message = "Choose an audio file first."; return }; source = PCMFileAudioSource(url: importedURL)
        }
        do {
            let prepared = try engine.prepare(source: source)
            guard let format = RelayAudioFormatNegotiator.select(sourceSampleRateHz: prepared.sourceFormat.sampleRate, sourceChannelCount: UInt16(prepared.sourceFormat.channelCount), peerCapabilities: formats) else { engine.cancelPreparation(prepared); return }
            developerBusy = true
            let generation = UUID()
            developerGeneration = generation
            transport.negotiateAudioFormat(format) { [weak self] result in
                guard let self else { return }
                guard self.developerGeneration == generation else { self.engine.cancelPreparation(prepared); return }
                self.developerBusy = false
                guard self.connected else { self.engine.cancelPreparation(prepared); return }
                do {
                    let accepted = try result.get()
                    var context = prepared.metricsContext
                    context["sourceSampleRateHz"] = String(prepared.sourceFormat.sampleRate)
                    context["sourceChannels"] = String(prepared.sourceFormat.channelCount)
                    context["wireAudioFormat"] = accepted.identifier
                    context["audioSampleRateHz"] = String(accepted.sampleRateHz)
                    context["audioChannels"] = String(accepted.channelCount)
                    context["audioSampleFormat"] = "Float32 little-endian interleaved"
                    self.transport.setMetricsContext(context)
                    try self.engine.start(preparedSource: prepared, using: accepted,
                        onPrepared: { _, _, _ in self.developerRunning = true },
                        onAudioPacket: { [weak self] in self?.transport.send($0) },
                        onCompletion: { [weak self] _ in self?.stopDeveloper() })
                } catch { self.engine.cancelPreparation(prepared); self.message = "Source could not start: \(error.localizedDescription)" }
            }
        } catch { message = "Source unavailable: \(error.localizedDescription)" }
    }
}



enum RelayControlResumeError: LocalizedError {
    case busy, noPreviousDevice, credentialsUnavailable, timedOut
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .busy: return "Relay is already connecting or starting audio. Wait for that action to finish."
        case .noPreviousDevice: return "Open Relay and connect to a paired Mac once before using this control."
        case .credentialsUnavailable: return "Unlock your iPhone, then tap Relay in Control Center again."
        case .timedOut: return "Relay could not start listening in time. Check that your Mac is awake, Relay is open, and both devices use the same network."
        case .failed(let message): return message
        }
    }
}
