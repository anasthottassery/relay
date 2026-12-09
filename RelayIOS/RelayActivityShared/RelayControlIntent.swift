import Foundation
import AppIntents
import WidgetKit

/// Presentation only. The app validates live playback before applying a control.
nonisolated struct RelayConnectionControlSnapshot: Codable, Equatable, Sendable {
    var sessionID: String?
    var peerName: String?
    var updatedAt: Date
    var streamID: String? = nil
    var playing: Bool? = nil
    // Keep the existing kind so installed Relay tiles adopt the new behavior.
    static let kind = "RelayListeningControl"
    static let suite = "group.mdat.Relay"
    static let storageKey = "connectionControl.v1"
    static let disconnected = Self(sessionID: nil, peerName: nil, updatedAt: .distantPast)
    static func read() -> Self {
        decode(UserDefaults(suiteName: suite)?.data(forKey: storageKey))
    }
    static func decode(_ data: Data?) -> Self {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data) else {
            return .disconnected
        }
        return value
    }
    func write() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.suite)?.set(data, forKey: Self.storageKey)
        ControlCenter.shared.reloadControls(ofKind: Self.kind)
    }
    func isFresh(at now: Date = Date()) -> Bool {
        sessionID != nil && now.timeIntervalSince(updatedAt) >= 0 && now.timeIntervalSince(updatedAt) < 90
    }
    func status(at now: Date = Date()) -> String {
        guard sessionID != nil else { return "Not connected" }
        return isFresh(at: now) ? "Connected" : "Check connection"
    }
}

@MainActor enum RelayPlaybackControlActions {
    /// True means the live stream handled the command; recovery stays in the app process.
    static var apply: ((String?, Bool) throws -> Bool)?
    static var resumePrevious: (() async throws -> Void)?

    static func request(streamID: String?, playing: Bool) async throws {
        if try perform(streamID: streamID, playing: playing) { return }
        // A stale Pause action never authorizes a new connection or audio stream.
        guard playing else { return }
        guard let resumePrevious else { throw RelayConnectionControlError.sessionUnavailable }
        try await resumePrevious()
    }

    static func perform(streamID: String?, playing: Bool) throws -> Bool {
        guard let apply else { return false }
        return try apply(streamID, playing)
    }
}

/// AudioPlaybackIntent runs the explicit playback action in the owning app.
/// Await reconnect/start without requesting a foreground scene.
struct RelayPlaybackControlIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Set Relay playback"
    static var supportedModes: IntentModes { [.background] }
    @Parameter(title: "Playing") var value: Bool
    @Parameter(title: "Stream") var streamID: String?
    init() {}
    init(streamID: String?) { self.streamID = streamID }
    func perform() async throws -> some IntentResult {
        defer { ControlCenter.shared.reloadControls(ofKind: RelayConnectionControlSnapshot.kind) }
        try await RelayPlaybackControlActions.request(streamID: streamID, playing: value)
        return .result()
    }
}

enum RelayConnectionControlError: LocalizedError {
    case sessionUnavailable
    var errorDescription: String? {
        "Relay could not start its playback service. Open Relay once, then retry this control."
    }
}

// Retain the previous installed action identifier for cached Control Center tiles.
// It forwards to the current playback behavior instead of disconnecting a peer.
enum RelayConnectionDestination: String, AppEnum {
    case devices, disconnect
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Relay connection action"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.devices: "Available devices", .disconnect: "Disconnect"]
}
struct RelayConnectionIntent: AudioPlaybackIntent {
    static var supportedModes: IntentModes { [.background] }
    static var title: LocalizedStringResource = "Manage Relay connection"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Action") var target: RelayConnectionDestination
    @Parameter(title: "Session") var sessionID: String?
    init() { target = .devices }
    func perform() async throws -> some IntentResult {
        let snapshot = RelayConnectionControlSnapshot.read()
        defer { ControlCenter.shared.reloadControls(ofKind: RelayConnectionControlSnapshot.kind) }
        try await RelayPlaybackControlActions.request(streamID: snapshot.streamID,
            playing: !(snapshot.playing == true && snapshot.isFresh()))
        return .result()
    }
}
