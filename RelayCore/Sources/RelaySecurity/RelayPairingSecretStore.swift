import Foundation
import Security

public enum RelayPairingSecretAccount: String {
    case macHost
    case iosPeer
}

public enum RelayPairingSecretError: LocalizedError, Equatable {
    case invalidSecretLength
    case randomGenerationFailed(OSStatus)
    case keychainFailure(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidSecretLength:
            "Relay pairing codes must contain exactly 32 bytes of secret material."
        case .randomGenerationFailed(let status):
            "Relay could not generate a secure pairing secret (Security status \(status))."
        case .keychainFailure(let status):
            "Relay could not access the pairing secret in Keychain (Security status \(status))."
        }
    }
}

/// Stores a 256-bit Relay TLS pre-shared key in the platform Keychain.
public enum RelayPairingSecretStore {
    private static let service = "com.relay.audio.pairing.v1"
    public static let secretLength = 32

    public static func load(for account: RelayPairingSecretAccount) throws -> Data? {
        var query = baseQuery(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw RelayPairingSecretError.keychainFailure(status)
        }
        guard let data = result as? Data, data.count == secretLength else {
            throw RelayPairingSecretError.invalidSecretLength
        }
        return data
    }

    public static func store(
        _ secret: Data,
        for account: RelayPairingSecretAccount
    ) throws {
        guard secret.count == secretLength else {
            throw RelayPairingSecretError.invalidSecretLength
        }

        let query = baseQuery(for: account)
        var attributes: [String: Any] = [
            kSecValueData as String: secret,
        ]
        #if os(iOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw RelayPairingSecretError.keychainFailure(updateStatus)
        }

        var addQuery = query
        for (key, value) in attributes {
            addQuery[key] = value
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw RelayPairingSecretError.keychainFailure(addStatus)
        }
    }

    public static func delete(for account: RelayPairingSecretAccount) throws {
        let status = SecItemDelete(baseQuery(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw RelayPairingSecretError.keychainFailure(status)
        }
    }

    public static func loadOrCreateHostSecret() throws -> Data {
        if let existing = try load(for: .macHost) { return existing }
        let secret = try generateSecret()
        try store(secret, for: .macHost)
        return secret
    }

    public static func generateSecret() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: secretLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw RelayPairingSecretError.randomGenerationFailed(status)
        }
        return Data(bytes)
    }

    /// Intentionally not a URL: scanned data never triggers navigation or selects
    /// a remote host. Show only inside the user's explicit pairing disclosure.
    public static func qrPayload(for secret: Data) -> String? {
        guard let code = pairingCode(for: secret) else { return nil }
        return "relay-pair:v1:" + code.replacingOccurrences(of: "-", with: "")
    }

    public static func parsePairingInput(_ value: String) -> Data? {
        if let identity = RelayPairingIdentity.parse(value) { return identity.secret }
        guard value.utf8.count <= 256 else { return nil }
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix("relay-pair:") {
            guard input.hasPrefix("relay-pair:v1:") else { return nil }
            return parsePairingCode(String(input.dropFirst("relay-pair:v1:".count)))
        }
        return parsePairingCode(input)
    }

    /// Parses a 64-character hexadecimal pairing code. Spaces and hyphens are
    /// accepted only as visual separators; every other character is rejected.
    public static func parsePairingCode(_ value: String) -> Data? {
        let characters = value.filter { !$0.isWhitespace && $0 != "-" }
        guard characters.count == secretLength * 2,
              characters.allSatisfy(\.isHexDigit) else { return nil }

        var bytes = [UInt8]()
        bytes.reserveCapacity(secretLength)
        var index = characters.startIndex
        for _ in 0..<secretLength {
            let next = characters.index(index, offsetBy: 2)
            guard let byte = UInt8(characters[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    public static func pairingCode(for secret: Data) -> String? {
        guard secret.count == secretLength else { return nil }
        let hex = secret.map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { start in
            let lower = hex.index(hex.startIndex, offsetBy: start)
            let upper = hex.index(lower, offsetBy: min(4, hex.count - start))
            return String(hex[lower..<upper])
        }.joined(separator: "-")
    }

    private static func baseQuery(for account: RelayPairingSecretAccount) -> [String: Any] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue
        ]
        // iOS uses its data-protection Keychain by default. On macOS, omit
        // kSecUseDataProtectionKeychain: its access-group entitlement is
        // unavailable in this app's local signing setup and causes -34018.
        // The standard user login Keychain remains protected at rest and avoids
        // requiring a shared Keychain capability or provisioning profile.
        return query
    }
}
