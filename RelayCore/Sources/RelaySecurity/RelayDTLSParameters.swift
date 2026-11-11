import Foundation
import Network
import RelayTLSBridge

/// Experimental datagram transport factory. Not selected by either application.
/// DTLS authenticates/encrypts individual messages without TCP's ordered stream.
public enum RelayDTLSParameters {
    public static func make(preSharedKey: Data) throws -> NWParameters {
        guard preSharedKey.count == RelayPairingSecretStore.secretLength else {
            throw RelayPairingSecretError.invalidSecretLength
        }
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .DTLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options.securityProtocolOptions, .DTLSv12)
        sec_protocol_options_append_tls_ciphersuite(options.securityProtocolOptions,
            tls_ciphersuite_t(rawValue: 0x00A8)!) // TLS_PSK_WITH_AES_128_GCM_SHA256
        // PSK authenticates the peer; no certificate authentication is requested.
        sec_protocol_options_set_peer_authentication_required(options.securityProtocolOptions, false)
        let key = [UInt8](preSharedKey)
        let identity = [UInt8]("relay-audio-dtls-probe-v1".utf8)
        key.withUnsafeBufferPointer { keyBytes in
            identity.withUnsafeBufferPointer { identityBytes in
                RelayTLSBridgeAddPreSharedKey(options.securityProtocolOptions,
                    keyBytes.baseAddress, keyBytes.count,
                    identityBytes.baseAddress, identityBytes.count)
            }
        }
        return NWParameters(dtls: options, udp: NWProtocolUDP.Options())
    }
}
