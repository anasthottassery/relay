# Testing the Relay Output driver without installing it

Run from the repository root as a normal Mac user with Xcode.

```sh
tools/RelayVirtualOutput/test-driver.sh
tools/RelayVirtualOutput/test-driver.sh --sanitize
```

The second command enables AddressSanitizer and UndefinedBehaviorSanitizer.
The executable constructs the plug-in through its exported factory and calls
the driver interface with a test host. The verifier is a test double here so
an unauthorized read and a subsequent authorized read can be compared exactly.
Run `tools/RelayVirtualOutput/test-auth.sh` separately for real signed processes.

## What to learn from the tests

| Contract | How the test could catch a bug |
| --- | --- |
| The device is output only | Enumerate the acquired box, translate the UID, filter owned objects and inspect both scopes. An input stream or input operation would change the privacy model. |
| One format | Read the stream format and try a conflicting rate. The read-only format must remain 48 kHz, stereo, interleaved Float32. |
| No silent corruption | Write pairs of positive and negative frame ordinals. Compare each recovered channel, header and payload length. These are synthetic numbers for a memory test only. |
| Permission before consumption | Deny one PID, then recover the same frames with the permitted PID. Size queries and short output buffers must never drain data. |
| Bounded overload | Fill the ring, force a dropped block, free some space and write across the wrap point. The next read must end at the gap, even if it has space left. |
| Clock and teardown | Advance at least one clock period. A second running client shares the first client's timeline. The last stop discards unread audio. Restart changes the seed. |

## Queue and timing

The HAL host controls the lifetime of one mixed output stream. The driver assumes
one serialized WriteMix producer and quiescent I/O at first start and final stop.
A control mutex serializes property readers and start/stop. The audio thread
never takes that mutex. Release/acquire publication protects both the PCM and the
frame ordinals until the reader releases the slots.

Capacity is 16,384 frames (about 341 ms at 48 kHz). This is a memory bound,
not an intended playout delay. Read size is capped at 4,096 frames. A full queue
rejects a whole incoming block. `firstFrame` counts frames offered to WriteMix
since first start, including rejected blocks. It is meaningful for nonempty
reads only. `droppedFrames` is cumulative over the driver instance's lifetime.
Generation changes on first start, including after the last client stops.

The timestamp period is separately set to 16,384 frames to satisfy the installed
SDK's 10,923-frame minimum for `kAudioDevicePropertyZeroTimeStampPeriod`.
The clock maps elapsed Mach ticks to whole periods since startup. This does
not force the audio callback or reader to wait for a whole timestamp period.

## Evidence boundary

On the development Mac, 12 cases passed both normally and with sanitizers.
The multiple-client test interleaves calls deterministically. It is not a race
detector or a real-time stress test. These results say nothing about system
registration, cross-process delivery, privacy UI, Wi-Fi, or perceived sound.
See the [experiment contract](../architecture/virtual-output-prototype.md).
