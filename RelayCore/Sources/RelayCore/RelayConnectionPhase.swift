import Foundation

/// UI behavior must not depend on the wording of a status message.
public enum RelayConnectionPhase: String, Sendable {
    case disconnected, connecting, validating, connected
    public var isBusy: Bool { self == .connecting || self == .validating }
    public var canConnect: Bool { self == .disconnected }
}

/// A Bonjour locator, not an authentication identity. The Keychain PSK still
/// authenticates every reconnect; this record contains no secret or IP address.
public struct RelayPeerBookmark: Codable, Equatable, Sendable {
    public let name: String
    public let domain: String
    public init(name: String, domain: String) { self.name = name; self.domain = domain }
    public static func serviceName(from displayName: String) -> String {
        var name = ""
        for character in displayName {
            guard name.utf8.count + String(character).utf8.count <= 63 else { break }
            if !character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                name.append(character)
            }
        }
        return name.trimmingCharacters(in: .whitespaces).isEmpty ? "RelayMac" : name
    }
    public var isValid: Bool {
        !name.isEmpty && name.utf8.count <= 63 && !domain.isEmpty && domain.utf8.count <= 255
            && !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            && !domain.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
}
