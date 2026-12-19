# Relay Output experiment

**EXPERIMENTAL, frozen** · Mac only · outside the Relay app targets

[ADR 0001](../decisions/0001-v1-core-audio-tap.md) retains the tap for V1.
The prototype checkpoint is `prototype/virtual-output-v0.1.0`.

Can a Mac application send its audio to a selectable output, like headphones,
and can Relay read that output safely without starting a capture tap? Test the
routing, privacy UI and recovery on a Mac before choosing this as a product
architecture. The current [tap](system-audio-capture.md) remains in use.
The original iPhone-to-Mac audio proof and Mac-to-iPhone playback still stand.

## Ownership and trust

```mermaid
flowchart LR
    App[Mac player] -->|selected output| HAL[Core Audio mixer]
    HAL -->|WriteMix| D[Relay Output driver]
    D --> Q[Bounded PCM queue]
    Q -->|authorized read| P[Diagnostic probe]
    P --> M[Frame counts and signal level]
```

The driver receives only audio routed to that output. A player with its own
device selection may bypass it. There is no input stream, microphone, process
tap, speaker pass-through, audio file, pairing or networking in this experiment.
The existing RelayMac sender and iPhone are outside this diagram. Playback
through the virtual device alone will be silent.

The driver runs in an audio server host, with a different lifetime and trust
boundary from the signed-in user's app. A custom property selector is public
metadata. Treating its name as a secret would expose the user's audio.

- **LOCKED for this experiment** — Deny each PCM read unless the client PID is
  valid, its effective UID matches the non-root console user, and Security
  validates the running code against the probe identifier and exact build hash.
  A denial must consume no PCM. Never perform these checks on the audio thread.
- **PROVISIONAL** — `Shared/RelayVirtualOutputBridge.h` defines a same-host
  40-byte header followed by up to 4,096 stereo Float32 frames at 48 kHz.
  Native endianness and layout are intentional. This is independent of Relay's
  network protocol. Readers check version, format, size and sample validity.
- **OPEN** — Can the sandboxed host resolve the calling process and marshal
  the data? How expensive are repeated checks? If macOS blocks them, the test
  fails. Do not relax the checks. Verify the menu bar on the target OS with
  the existing tap stopped. No assumption about the privacy indicator is safe.

## Limits of the trust check

Run `tools/RelayVirtualOutput/test-auth.sh` as the logged-in Mac user. Two
live signed fixtures share an identifier. Only the pinned build should pass.
An ordinary process test cannot prove the audio server host has the same access.

An ad-hoc signature binds this local build pair. It confers no distribution trust.
PID checks lack an audit token. The same user can run multiple copies of the
probe, which would divide reads. Before shipping, require a session-bound
reader, explicit listening consent, revocation on user switch, independent
recovery after an app crash, signing and an install/update/removal design.
The diagnostic reader must never become a public raw audio API.

See Apple's [audio server plug-in sample](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in)
and the installed SDK's `AudioServerPlugIn.h` for the host contract.
