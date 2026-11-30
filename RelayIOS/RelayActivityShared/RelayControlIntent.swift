import Foundation
import AppIntents
import WidgetKit

/// Presentation only. The app validates the exact live session before disconnecting.
nonisolated struct RelayConnectionControlSnapshot: Codable, Equatable, Sendable {
    var sessionID: String?
    var peerName: String?
    var updatedAt: Date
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

@MainActor enum RelayConnectionActions {
    static var disconnect: ((String) throws -> Void)?
}

enum RelayConnectionDestination: String, AppEnum {
    case devices, disconnect
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Relay connection action"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .devices: "Available devices", .disconnect: "Disconnect"
    ]
}

/// OpenIntent brings the owning app forward. The widget never owns a connection,
/// uses playback privileges for idle control, or writes a pretend disconnected state.
struct RelayConnectionIntent: OpenIntent {
    static var title: LocalizedStringResource = "Manage Relay connection"
    @Parameter(title: "Action") var target: RelayConnectionDestination
    @Parameter(title: "Session") var sessionID: String?
    init() { target = .devices; sessionID = "" }
    init(sessionID: String?) {
        target = sessionID == nil ? .devices : .disconnect
        self.sessionID = sessionID ?? ""
    }
    func perform() async throws -> some IntentResult {
        try await MainActor.run {
            switch target {
            case .devices:
                RelayControlNavigation.shared.devicesRequest = UUID()
            case .disconnect:
                guard let sessionID, !sessionID.isEmpty, let disconnect = RelayConnectionActions.disconnect else {
                    throw RelayConnectionControlError.sessionUnavailable
                }
                try disconnect(sessionID)
            }
        }
        ControlCenter.shared.reloadControls(ofKind: RelayConnectionControlSnapshot.kind)
        return .result()
    }
}

enum RelayConnectionControlError: LocalizedError {
    case sessionUnavailable
    var errorDescription: String? {
        "That Relay connection is no longer active. Check the current device in Relay."
    }
}
