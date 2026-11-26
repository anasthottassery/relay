import Foundation
import Security

/// A locator becomes trusted only after TLS and the matching Hello identity succeed.
public struct RelayPairingIdentity: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let secret: Data
    public init(id: UUID, name: String, secret: Data) {
        self.id = id; self.name = name; self.secret = secret
    }
    public var serviceName: String { "Relay-" + id.uuidString }
    public var payload: String? {
        guard secret.count == 32, !name.isEmpty, name.utf8.count <= 200,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let data = try? JSONEncoder().encode(self) else { return nil }
        return "relay-pair:v2:" + data.base64EncodedString()
    }
    public static func parse(_ text: String) -> Self? {
        guard text.utf8.count <= 2048 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("relay-pair:v2:"),
              let data = Data(base64Encoded: String(value.dropFirst("relay-pair:v2:".count))),
              let result = try? JSONDecoder().decode(Self.self, from: data),
              result.secret.count == 32, !result.name.isEmpty, result.name.utf8.count <= 200,
              !result.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return result
    }
}

public enum RelayDeviceIdentity {
    /// Stable across host key rotation; losing app preferences requires re-pairing.
    public static func hostID(defaults: UserDefaults = .standard) -> UUID {
        if let value = defaults.string(forKey: "relay.hostIdentity.v1"), let id = UUID(uuidString: value) { return id }
        let id = UUID(); defaults.set(id.uuidString, forKey: "relay.hostIdentity.v1"); return id
    }
    public static func secret(for id: UUID) throws -> Data? {
        var query = query(id); query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw RelayPairingSecretError.keychainFailure(status) }
        guard let data = value as? Data, data.count == 32 else { throw RelayPairingSecretError.invalidSecretLength }
        return data
    }
    public static func save(_ secret: Data, for id: UUID) throws {
        guard secret.count == 32 else { throw RelayPairingSecretError.invalidSecretLength }
        let query = query(id)
        var attributes: [String: Any] = [kSecValueData as String: secret]
        #if os(iOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecSuccess { return }
        guard result == errSecItemNotFound else { throw RelayPairingSecretError.keychainFailure(result) }
        let add = query.merging(attributes) { _, value in value }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw RelayPairingSecretError.keychainFailure(status) }
    }
    public static func forget(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RelayPairingSecretError.keychainFailure(status) }
    }
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.relay.audio.device-pairing.v2",
         kSecAttrAccount as String: id.uuidString]
    }
}
