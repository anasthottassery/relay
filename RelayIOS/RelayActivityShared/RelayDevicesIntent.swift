import AppIntents
import Combine
import Foundation
import WidgetKit

/// In-memory navigation only: no device cache, credentials or background browsing.
@MainActor final class RelayControlNavigation: ObservableObject {
    static let shared = RelayControlNavigation()
    @Published var devicesRequest: UUID?
    @Published var resumeRequest: UUID?
    @Published var playbackRequest: UUID?
}

enum RelayControlDestination: String, AppEnum {
    case devices
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Relay screen"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.devices: "Devices"]
}

struct RelayDevicesIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open Relay devices"
    @Parameter(title: "Screen") var target: RelayControlDestination
    init() { target = .devices }
    func perform() async throws -> some IntentResult {
        await MainActor.run { RelayControlNavigation.shared.devicesRequest = UUID() }
        return .result()
    }
}


enum RelayResumeDestination: String, AppEnum {
    case listening
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Relay listening"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.listening: "Resume"]
}

struct RelayResumeIntent: AudioPlaybackIntent {
    static var supportedModes: IntentModes { [.background] }
    static var title: LocalizedStringResource = "Resume Relay"
    @Parameter(title: "Destination") var target: RelayResumeDestination
    init() { target = .listening }
    func perform() async throws -> some IntentResult {
        defer { ControlCenter.shared.reloadControls(ofKind: RelayConnectionControlSnapshot.kind) }
        try await RelayPlaybackControlActions.request(streamID: RelayConnectionControlSnapshot.read().streamID, playing: true)
        return .result()
    }
}
