import AppIntents

/// ActivityKit executes LiveActivityIntent in the app process. The widget has
/// no transport, network credentials or independent playback state.
struct RelayListeningIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Control Relay listening"
    static var description = IntentDescription("Pause or resume audio from your connected Mac.")
    @Parameter(title: "Stream") var streamID: String
    @Parameter(title: "Pause") var paused: Bool
    init() {}
    init(streamID: String, paused: Bool) { self.streamID = streamID; self.paused = paused }
    func perform() async throws -> some IntentResult {
        await MainActor.run { RelayActivityActions.apply?(streamID, paused) }
        return .result()
    }
}

@MainActor enum RelayActivityActions {
    static var apply: ((String, Bool) -> Void)?
}
