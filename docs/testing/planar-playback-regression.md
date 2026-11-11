# Playback graph format regression

On 2026-11-11 an isolated AVAudioEngine diagnostic reproduced an uncaught
`com.apple.coreaudio.avfaudio` exception, OSStatus -10868, when connecting the
player to the mixer with 48 kHz stereo interleaved Float32. This is an Objective-C
exception; Swift `do/catch` around engine.start does not catch a graph connection
exception that happens earlier.

Both players now use planar Float32 for their graph and scheduled buffers.
Relay's wire format stays interleaved little-endian Float32. The shared pure
deinterleaver converts L0,R0,L1,R1 into left and right channel arrays before copying
into AVAudioPCMBuffer. It runs on the playback queue, outside the render callback.

Regression tests use literal byte fixtures independent of the encoder, covering
stereo order, negative values, mono, incomplete frames and invalid channel count.
The isolated planar graph check and platform builds complement these tests.
This fixes a reproduced crash; audible dropout and long-duration drift still need
the actual device run. Avoid describing an engine graph format as a wire format.
