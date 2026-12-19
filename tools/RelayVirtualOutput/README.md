# Relay Output (Prototype)

**Local macOS experiment.** This tests one question. Can a player route its
audio to a virtual output and deliver a usable stream to an authorized reader
without Relay starting a capture tap?

**Selecting this device can silence the Mac.** There is no speaker pass-through
or iPhone sender in this build. The normal apps still use their existing path.
Close the current sharing session before observing macOS privacy indicators.

## 1. Build and inspect without installing

From the repository root, on the development Mac, using Xcode and Python 3
as the logged-in console user, run the following commands.

```sh
cd tools/RelayVirtualOutput
./build.sh
./review.sh
cat .build/SHA256SUMS
```

The scripts use the native architecture and a macOS 14 deployment target.
They never install the plug-in, restart audio services or select a device.
Build outputs stay in the ignored `.build` directory. Keep the matching pair.
Rebuilding the reader may change its code hash and require a new driver build.

| Artifact | What it does |
| --- | --- |
| `.build/RelayVirtualOutput.driver` | The only bundle proposed for system installation. Its four files are the driver executable, Info.plist, Apple sample license and code signature resources. |
| `.build/relay-output-probe` | Local command-line reader. Reports frame counts, nonzero samples, RMS level, queue drops and generation changes. No recording or networking. |
| `.build/probe-requirement.txt` | The signed reader identifier and code hash expected by this driver. |
| `.build/SHA256SUMS` | Local file checksums for comparing a build to the reviewed copy. They provide no independent distribution trust. |
| `.build/bundle-tests.log` | Simulated route tests, including intentionally rejected calls. No live device data. |

Study the [design and trust boundary](../../docs/architecture/virtual-output-prototype.md)
and the [driver tests](../../docs/testing/virtual-output-driver.md). The package
test loads the actual signed bundle through its registered factory in a test
process. It supplies a suspended copy of the probe as the caller identity and
substitutes the system routing calls. It tests denied access before switching,
delayed switching and restoration, an interrupt, malformed data, no frames,
a user changing output and a missing previous device. The real host controls
the caller PID and data transfer on macOS. That part still needs a live test.

## 2. Installation requires a separate decision

This is an ad-hoc signed development build. Test on a Mac where a reboot and
temporary loss of audio are acceptable. Keep a working physical output available.
Record its name, the OS build, the reviewed checksums and the starting privacy
indicators. End calls, close audio work and stop Relay's normal sharing session.

Follow [Apple's plug-in setup](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in)
only after review and administrator approval. The sole destination is
`/Library/Audio/Plug-Ins/HAL/RelayVirtualOutput.driver`. Leave the probe in
the project. If an item already exists at that destination, stop and identify it.
Do not overwrite another installation. Stage only the reviewed bundle with
root ownership and no group or world write access. Verify its signature and
contents before placing it in HAL. Reboot at an agreed time. Do not disable
platform protections or remove the reader check to make it load.

## 3. Live checks after installation

Run each command from `tools/RelayVirtualOutput` separately. Start with
`.build/relay-output-probe --inspect`. This only reads metadata. In Audio MIDI
Setup, verify one stereo output, zero input streams, 48 kHz Float32 and
the expected name. Confirm the original output is still selected. If absent
or unexpected, stop here and investigate registration.

For a test with no change to the Mac default, select Relay Output in a
player that supports per-app routing and run `.build/relay-output-probe --observe 10`.
Play an ordinary non-silent local clip. Restore the player's original choice.
If access fails, keep the exact error and check whether the host can validate
the caller and return the custom property. Never broaden access as a workaround.

For a separately authorized default-output test, start the same clip in a player
that follows the system output. Run `.build/relay-output-probe --route 10`.
The probe checks the reader before switching, saves the previous UID, waits
for the route change, reads for a bounded interval, then attempts restoration
only if Relay remains selected. Both observation modes accept 1–60 seconds.
System calls can add time. A route race or forced termination can defeat cleanup.

| Check | Record |
| --- | --- |
| Signal | Frames, nonzero samples, RMS, dropped frames and generation changes. Zero frames is a failed run. Silent frames do not prove audible content. |
| Privacy | Compare the menu bar before, during and after the test. Record which process macOS identifies. Never hide or suppress an indicator. |
| End and interrupt | Check the previous output and audible playback after normal completion. Repeat and press Control-C. |
| User override | Select another physical output midway. Confirm the probe exits without overwriting the choice. |
| Stability | Repeat with a longer clip and record CPU, memory, missing blocks and any audio-service errors. Compare the runs. |

A passing local handoff says nothing about Wi-Fi or iPhone playback. Only
after these checks should a separate RelayMac source feed the existing
packetizer and sender. That work needs explicit start, pause, route ownership,
crash recovery, user-switch isolation and a bounded session for the reader.

## 4. Recovery and rollback

If sound disappears, select the normal output under **System Settings → Sound →
Output** and check any player-specific setting. Stop the probe. A crash or a
forced kill can leave Relay selected. Recheck after a reboot.

To roll back, first switch away from Relay. Verify the installed bundle identifier
is `mdat.Relay.VirtualOutput.prototype` and compare it with the reviewed files.
Have an administrator move only that bundle outside the HAL directory to a
safe backup location. Reboot, confirm the device is gone from Audio MIDI Setup
and check the original speakers or headphones. Leave other audio drivers alone.
