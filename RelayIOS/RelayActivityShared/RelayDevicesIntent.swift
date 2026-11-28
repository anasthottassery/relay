import AppIntents
import Combine
import Foundation

/// In-memory navigation only: no device cache, credentials or background browsing.
@MainActor final class RelayControlNavigation: ObservableObject {
    static let shared = RelayControlNavigation()
    @Published var devicesRequest: UUID?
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
