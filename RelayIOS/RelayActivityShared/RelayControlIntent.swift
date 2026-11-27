import Foundation
import AppIntents
import WidgetKit

nonisolated struct RelayControlSnapshot: Codable, Equatable, Sendable {
    var streamID: String?
    var isOn: Bool
    var updatedAt: Date
    static let kind = "RelayListeningControl"
    static let suite = "group.mdat.Relay"
    static func read() -> Self {
        guard let data = UserDefaults(suiteName: suite)?.data(forKey: "listeningControl"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else {
            return .init(streamID: nil, isOn: false, updatedAt: .distantPast)
        }
        return value
    }
    func write() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.suite)?.set(data, forKey: "listeningControl")
        ControlCenter.shared.reloadControls(ofKind: Self.kind)
    }
    func isFresh(at now: Date = Date()) -> Bool {
        streamID != nil && now.timeIntervalSince(updatedAt) >= 0 && now.timeIntervalSince(updatedAt) < 90
    }
}

/// Executes in the app process and validates the exact stream, like Live Activity.
struct RelayControlIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Set Relay listening"
    @Parameter(title: "Listening") var value: Bool
    @Parameter(title: "Stream") var streamID: String
    init() {}
    init(streamID: String) { self.streamID = streamID }
    func perform() async throws -> some IntentResult {
        try await MainActor.run {
            guard !streamID.isEmpty, let apply = RelayActivityActions.apply else {
                throw RelayActivityControlError.streamUnavailable
            }
            try apply(streamID, !value)
        }
        ControlCenter.shared.reloadControls(ofKind: RelayControlSnapshot.kind)
        return .result()
    }
}
