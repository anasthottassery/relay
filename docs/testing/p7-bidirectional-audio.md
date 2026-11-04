# P7 — Bidirectional audio test procedure

## Preconditions

- Build matching P7 versions of RelayMac and RelayIOS (both use control protocol v3).
- Put both devices on the same reachable local network and connect the iPhone to the Mac host.
- Use headphones for simultaneous microphone and playback tests to reduce acoustic feedback.
- Keep the negotiated format, output route, network, and test duration consistent when comparing reports.

## Test each direction alone

### Mac → iPhone

1. In RelayMac, select **Mono** and send the bundled test fixture. The iPhone should show the negotiated Mac→iPhone format and play the 5-second fixture.
2. Save or allow the disconnect report, then confirm Mac `sentAudioPackets` and iOS `receivedAudioPackets` increase. iOS `playbackBuffer` should contain occupancy and target samples.
3. Repeat with **Stereo L/R** using headphones. The left channel is 440 Hz and the right is 880 Hz. Confirm the channels remain distinct by listening or recording the output route.

### iPhone → Mac

1. Start the iPhone generated tone or bundled mono fixture. Mac should accept the format and play it through its selected output route.
2. Save the Mac and iPhone reports. Confirm iOS sends audio packets, Mac receives them, and Mac `playbackBuffer` records the receiver behavior.
3. Repeat with the bundled stereo fixture and headphones/known left-right outputs.

## Test both directions together

1. Start a Mac fixture stream and wait for the iPhone to show that the incoming stream is active.
2. While the Mac→iPhone stream is active, start a longer iPhone source (microphone or an imported audio file) so iPhone→Mac overlaps the Mac fixture.
3. Confirm that both endpoints report sent and received audio packets and that each receiver's buffer metrics continue changing.
4. Stop one direction while the other continues. Confirm that only the matching receiver stops and the remaining audio continues.
5. Stop the second direction, disconnect, reconnect, and repeat. Check that stale stream IDs or audio do not appear in the new session.
6. Review both endpoint reports with `relay-metrics-compare`. It compares endpoint device roles and prints packet, buffer, underrun, and overflow differences when both reports include the P6 group.

## Record with every run

Record the devices and OS versions, audio formats and routes, source, whether full duplex was active, duration, any audible interruption/echo, and the report filenames. Compare against runs with the same conditions. Current latency and underrun thresholds remain unapproved until device evidence is reviewed.

## Limits

- Simulator builds do not verify physical microphone routing, speaker/headphone behavior, or duplex audio-session behavior.
- The Mac sender is a bundled test fixture, not macOS system-audio capture.
- iOS does not capture other apps' system audio. Use supported in-app sources.
- No echo cancellation or audio-route-change recovery is implemented by P7.
- A successful packet count does not prove that every sample reached the output device or sounded correct.
