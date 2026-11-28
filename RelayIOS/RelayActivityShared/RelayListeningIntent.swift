import AppIntents
import Foundation

/// AudioPlaybackIntent identifies a playback action executed in the app process. The widget has
/// no transport, network credentials or independent playback state.
struct RelayListeningIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Control Relay listening"
    static var description = IntentDescription("Pause or resume audio from your connected Mac.")
    @Parameter(title: "Stream") var streamID: String
    @Parameter(title: "Pause") var paused: Bool
    init() {}
    init(streamID: String, paused: Bool) { self.streamID = streamID; self.paused = paused }
    func perform() async throws -> some IntentResult {
        try await MainActor.run {
            guard let apply = RelayActivityActions.apply else {
                throw RelayActivityControlError.streamUnavailable
            }
            try apply(streamID, paused)
        }
        return .result()
    }
}

@MainActor enum RelayActivityActions {
    static var apply: ((String, Bool) throws -> Void)?

    /// The receiver remains authoritative. Always acknowledge matching requests,
    /// including duplicate pauses and failed audio activation, with actual state.
    static func handleRemoteRequest(streamID: UUID, paused: Bool?, activeStreamID: UUID?,
                                    acknowledge: () -> Void) {
        guard streamID == activeStreamID, let paused, let apply else { return }
        try? apply(streamID.uuidString, paused)
        acknowledge()
    }
}

enum RelayActivityControlError: LocalizedError {
    case streamUnavailable
    case audioUnavailable
    var errorDescription: String? {
        switch self {
        case .streamUnavailable: return "This Relay stream is no longer available. Open Relay to reconnect."
        case .audioUnavailable: return "Relay could not resume audio. Finish the call or other audio, then try again."
        }
    }
}
