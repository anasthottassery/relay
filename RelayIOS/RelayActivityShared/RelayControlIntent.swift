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
    /// True means the live stream handled the command. False requests foreground recovery.
    static var apply: ((String?, Bool) throws -> Bool)?

    static func perform(streamID: String?, playing: Bool) throws -> Bool {
        guard let apply else { return false }
        return try apply(streamID, playing)
    }
}

/// Live playback stays in the owning app via AudioPlaybackIntent. Reconnection
/// deliberately foregrounds the app so discovery, Keychain and errors are visible.
struct RelayPlaybackControlIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Set Relay playback"
    static var supportedModes: IntentModes { [.foreground(.dynamic)] }
    @Parameter(title: "Playing") var value: Bool
    @Parameter(title: "Stream") var streamID: String?
    init() {}
    init(streamID: String?) { self.streamID = streamID }
    func perform() async throws -> some IntentResult {
        let handled = try await MainActor.run {
            try RelayPlaybackControlActions.perform(streamID: streamID, playing: value)
        }
        if !handled {
            if systemContext.currentMode == .background {
                guard systemContext.currentMode.canContinueInForeground else {
                    throw RelayConnectionControlError.sessionUnavailable
                }
                try await continueInForeground(alwaysConfirm: false)
            }
            await MainActor.run { RelayControlNavigation.shared.resumeRequest = UUID() }
        }
        ControlCenter.shared.reloadControls(ofKind: RelayConnectionControlSnapshot.kind)
        return .result()
    }
}

enum RelayConnectionControlError: LocalizedError {
    case sessionUnavailable
    var errorDescription: String? {
        "Open Relay to reconnect to your previous Mac and resume listening."
    }
}

// Retain the previous installed action identifier for cached Control Center tiles.
// It forwards to the current playback behavior instead of disconnecting a peer.
enum RelayConnectionDestination: String, AppEnum {
    case devices, disconnect
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Relay connection action"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.devices: "Available devices", .disconnect: "Disconnect"]
}
struct RelayConnectionIntent: OpenIntent {
    static var title: LocalizedStringResource = "Manage Relay connection"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Action") var target: RelayConnectionDestination
    @Parameter(title: "Session") var sessionID: String?
    init() { target = .devices }
    func perform() async throws -> some IntentResult {
        await MainActor.run { RelayControlNavigation.shared.playbackRequest = UUID() }
        return .result()
    }
}
