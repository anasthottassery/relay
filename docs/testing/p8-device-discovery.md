# P8 — Discovery and connection test procedure

## Automated validation

Run the RelayCore unit suite, then build the RelayIOS Simulator and RelayMac schemes. These checks validate shared protocol behavior and platform compilation; they do not validate Bonjour between devices.

## Device procedure

Use one Mac and one iPhone on the same local Wi-Fi network.

1. Launch RelayMac and confirm that its UI reports the `_relay-audio._tcp` service as available.
2. Launch RelayIOS in the foreground and allow Local Network access when iOS asks.
3. Confirm that RelayMac appears once in the peer list. Confirm the Mac name is displayed even if Bonjour renamed a duplicate service.
4. Select the Mac and confirm the iOS app reports TCP connection followed by a successful Relay hello/ack session.
5. Start the iPhone-to-Mac fixture or microphone path and verify the Mac reports the negotiated format and audio state.
6. Start the Mac-to-iPhone fixture and verify the iPhone reports its negotiated format and audio state.
7. Run both directions together, then stop each direction independently. Confirm that stopping one leaves the other active.
8. Disconnect the Mac from Wi-Fi or quit RelayMac. Confirm the iPhone reports disconnection and clears both audio-stream states.
9. Relaunch RelayMac, rediscover it, reconnect, and repeat a short audio run.
10. Deny Local Network permission in Settings and relaunch. Confirm discovery/connection failure is visible; restore permission and retry.

## Record for each run

- iOS and macOS version, device models, app build, and Wi-Fi topology.
- Whether local-network permission was already granted or prompted.
- Discovery time, time to TCP ready, and time to hello/ack.
- Direction(s), negotiated format(s), duration, and saved endpoint metric reports.
- Disconnect/reconnect result and any error shown.

## Exit criteria

- Bonjour consistently finds the Mac without entering an address.
- Discovery, connection, protocol negotiation, and streaming failures are distinguishable.
- Both directions work after discovery, and each can be stopped independently.
- A disconnect clears the session and allows a manual rediscovery/reconnect.

Do not mark P8 hardware verification complete based only on a successful Simulator build. Record physical-device results separately from automated tests.
