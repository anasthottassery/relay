import Foundation
import Network
import RelayTLSBridge

/// Authenticated datagram transport for the negotiated live-media connection.
/// DTLS authenticates/encrypts individual messages without TCP's ordered stream.
public enum RelayDTLSParameters {
    /// Raw stereo PCM is a moderate-rate, constant real-time flow. This requests
    /// low-delay scheduling; it neither reserves Wi-Fi airtime nor guarantees it.
    public static let mediaServiceClass: NWParameters.ServiceClass = .interactiveVideo
    /// Only the compact Mac sender participates in this one-launch experiment.
    /// The iPhone's return grants use the original service class throughout.
    public static func senderServiceClass(compact16: Bool,
                                          arguments: [String] = ProcessInfo.processInfo.arguments) -> NWParameters.ServiceClass {
        #if DEBUG && os(macOS)
        if compact16, arguments.contains("--relay-test-compact-voice") { return .interactiveVoice }
        #endif
        return mediaServiceClass
    }

    static func senderParameters(preSharedKey: Data, compact16: Bool,
                                 arguments: [String] = ProcessInfo.processInfo.arguments) throws -> NWParameters {
        let parameters = try make(preSharedKey: preSharedKey)
        parameters.serviceClass = senderServiceClass(compact16: compact16, arguments: arguments)
        return parameters
    }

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
        let identity = [UInt8]("relay-media-v1".utf8)
        key.withUnsafeBufferPointer { keyBytes in
            identity.withUnsafeBufferPointer { identityBytes in
                RelayTLSBridgeAddPreSharedKey(options.securityProtocolOptions,
                    keyBytes.baseAddress, keyBytes.count,
                    identityBytes.baseAddress, identityBytes.count)
            }
        }
        let parameters = NWParameters(dtls: options, udp: NWProtocolUDP.Options())
        parameters.serviceClass = mediaServiceClass
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.shouldCalculateReceiveTime = true
        }
        return parameters
    }
}
