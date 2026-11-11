import Foundation
import Network
import RelayTLSBridge

public enum RelayTLSParameters {
    private static let pskIdentity = Data("relay-audio-v1".utf8)

    /// Creates TLS 1.2 Network.framework parameters that require the Relay V1
    /// 256-bit pre-shared pairing key. There is no plaintext fallback.
    public static func make(preSharedKey: Data) throws -> NWParameters {
        guard preSharedKey.count == RelayPairingSecretStore.secretLength else {
            throw RelayPairingSecretError.invalidSecretLength
        }

        let tlsOptions = NWProtocolTLS.Options()
        // Network.framework's PSK support is limited to TLS 1.2. Apple documents
        // that PSK does not work with TLS 1.3, so pin the protocol and cipher
        // suite explicitly instead of silently negotiating a certificate mode.
        sec_protocol_options_set_min_tls_protocol_version(
            tlsOptions.securityProtocolOptions,
            .TLSv12
        )
        sec_protocol_options_set_max_tls_protocol_version(
            tlsOptions.securityProtocolOptions,
            .TLSv12
        )
        sec_protocol_options_append_tls_ciphersuite(
            tlsOptions.securityProtocolOptions,
            tls_ciphersuite_t(rawValue: 0x00A8)! // TLS_PSK_WITH_AES_128_GCM_SHA256
        )
        sec_protocol_options_set_peer_authentication_required(
            tlsOptions.securityProtocolOptions,
            false
        )
        let key = [UInt8](preSharedKey)
        let identity = [UInt8](pskIdentity)
        key.withUnsafeBufferPointer { keyBuffer in
            identity.withUnsafeBufferPointer { identityBuffer in
                RelayTLSBridgeAddPreSharedKey(
                    tlsOptions.securityProtocolOptions,
                    keyBuffer.baseAddress,
                    keyBuffer.count,
                    identityBuffer.baseAddress,
                    identityBuffer.count
                )
            }
        }
        let tcpOptions = NWProtocolTCP.Options()
        // Audio packets already have an application cadence. Do not add TCP's
        // small-write coalescing delay; this does not remove loss/retransmit delay.
        tcpOptions.noDelay = true
        let parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        // Live remote speaker audio has a low-latency requirement. This is a
        // scheduling request to the OS/network, not a delivery guarantee.
        parameters.serviceClass = .interactiveVoice
        return parameters
    }
}
