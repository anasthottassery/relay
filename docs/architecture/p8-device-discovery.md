# P8 — Device discovery and connection management

## Status

Implementation is present on `feature/relay-v1-roadmap`. Both app targets build. Bonjour behavior still needs a Mac-to-iPhone device run.

## Decision

Relay V1 uses Bonjour over Apple's Network framework to find the Mac host on the local network. The Mac advertises `_relay-audio._tcp` while its TLS-protected TCP listener is active. The iOS app browses for that service and connects to the resolved `NWEndpoint`; it does not construct an IP address from discovery data.

The existing Relay hello exchange remains the session-compatibility check. Discovery means only that a service was advertised. It does not mean the peer is reachable, running a compatible Relay protocol, or ready to stream.

## Boundaries

- **Discovery:** `RelayPeerBrowser` owns `NWBrowser`, peer result mapping, browse state, and cancellation.
- **Transport:** `RelayTransport` owns the TCP listener or connection, byte framing, protocol messages, and cleanup.
- **Session:** the existing hello/ack exchange validates protocol version and audio capabilities after TCP becomes ready.
- **Audio:** capture, receive, buffering, and playback remain separate from the discovery lifecycle.

The Mac supports one active iPhone connection in V1. A disconnected iPhone can be selected from discovery again. V1 does not automatically reconnect or keep browsing while the iOS app is backgrounded.

## Connection states

The iOS UI exposes discovery results separately from connection status. Its sequence is:

```text
Discovery stopped → Searching → RelayMac available
                                  ↓ user selects a peer
Disconnected → Connecting → TCP ready → Hello/ack validated → Connected
                                                       ↓
                                                    Streaming
```

Discovery waiting/failure, TCP failure, hello timeout, and audio-stream state are reported separately. Disconnect cleanup stops both audio directions and clears the active session; the user can browse and connect again.

## Local-network privacy

Both app bundles declare the `_relay-audio._tcp` Bonjour service and explain their local-network use. The iOS app continues to request microphone permission only when microphone capture starts.

## Known limits

- Discovery is intended for the same local network; no internet rendezvous or BLE discovery is included.
- The Mac accepts one active peer at a time.
- Automatic reconnect and background discovery are outside V1.
- Local-network permission denial is reported by the browser/connection state; the app cannot change the user's Settings choice.
- Bonjour registration, service resolution, and actual iOS-to-Mac audio still require physical-device validation.
