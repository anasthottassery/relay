#ifndef RELAY_VIRTUAL_OUTPUT_BRIDGE_H
#define RELAY_VIRTUAL_OUTPUT_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

#define RELAY_VIRTUAL_OUTPUT_UID "mdat.Relay.VirtualOutput.prototype.v1"
#define RELAY_VIRTUAL_OUTPUT_NAME "Relay Output (Prototype)"
#define RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY ((uint32_t)0x7270636d) /* rpcm */
#define RELAY_VIRTUAL_OUTPUT_BRIDGE_VERSION 1u
#define RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE 48000u
#define RELAY_VIRTUAL_OUTPUT_CHANNELS 2u
#define RELAY_VIRTUAL_OUTPUT_MAX_READ_FRAMES 4096u

// Local same-host HAL property ABI. All fields and Float32 samples are native
// endian. No network framing or pairing credentials cross this prototype ABI.
// CFData is exactly this 40-byte header followed by frameCount stereo frames.
// Consumers validate every field and byte count before reading samples.
typedef struct RelayVirtualOutputPCMHeader {
    uint32_t version;
    uint32_t sampleRate;
    uint32_t channels;
    uint32_t frameCount;
    uint64_t generation;
    uint64_t firstFrame;
    uint64_t droppedFrames;
} RelayVirtualOutputPCMHeader;

_Static_assert(sizeof(RelayVirtualOutputPCMHeader) == 40, "Bridge ABI changed");

// Non-real-time property calls only. Verify the caller against the exact signed
// probe designated requirement embedded at build time. No permissive fallback.
bool RelayVirtualOutputAuthorizeClient(pid_t pid);

#endif
