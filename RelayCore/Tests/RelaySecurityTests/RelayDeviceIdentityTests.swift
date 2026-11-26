import Foundation
import Testing
@testable import RelaySecurity

struct RelayDeviceIdentityTests {
    @Test func identityRoundTripAndLegacySecretParsing() throws {
        let identity = RelayPairingIdentity(id: UUID(), name: "Anas’s Mac", secret: Data(repeating: 42, count: 32))
        let payload = try #require(identity.payload)
        #expect(RelayPairingIdentity.parse(payload) == identity)
        #expect(RelayPairingSecretStore.parsePairingInput(payload) == identity.secret)
        #expect(identity.serviceName == "Relay-" + identity.id.uuidString)
    }
    @Test func invalidIdentityCannotBecomeTrustMaterial() throws {
        for name in ["", String(repeating: "a", count: 201), "Mac\nspoof"] {
            let identity = RelayPairingIdentity(id: UUID(), name: name, secret: Data(repeating: 42, count: 32))
            let payload = "relay-pair:v2:" + (try JSONEncoder().encode(identity)).base64EncodedString()
            #expect(RelayPairingIdentity.parse(payload) == nil)
        }
        #expect(RelayPairingIdentity(id: UUID(), name: "Mac", secret: Data()).payload == nil)
        #expect(RelayPairingIdentity.parse(String(repeating: "a", count: 2049)) == nil)
        #expect(RelayPairingIdentity.parse("relay-pair:v3:unknown") == nil)
    }
    @Test func hostIdentitySurvivesRepeatedReads() throws {
        let suite = "RelayIdentityTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = RelayDeviceIdentity.hostID(defaults: defaults)
        #expect(RelayDeviceIdentity.hostID(defaults: defaults) == id)
    }
}
