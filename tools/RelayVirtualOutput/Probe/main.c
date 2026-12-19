// Relay virtual-output diagnostic reader. No microphone, input IO or capture tap.
// This prototype intentionally does not persist PCM or create network connections.
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "../Shared/RelayVirtualOutputBridge.h"

static volatile sig_atomic_t stop_signal;

static void stop_handler(int signal_number) { stop_signal = signal_number; }

static AudioObjectPropertyAddress address(AudioObjectPropertySelector selector,
                                           AudioObjectPropertyScope scope) {
    return (AudioObjectPropertyAddress){selector, scope, kAudioObjectPropertyElementMain};
}

static bool read_property(AudioObjectID object, AudioObjectPropertyAddress property,
                          UInt32 expected_size, void *value) {
    UInt32 size = expected_size;
    OSStatus result = AudioObjectGetPropertyData(object, &property, 0, NULL, &size, value);
    if (result != noErr || size != expected_size) {
        fprintf(stderr, "Audio property read failed (%d, size %u; expected %u).\n",
                (int)result, (unsigned)size, (unsigned)expected_size);
        return false;
    }
    return true;
}

static CFStringRef device_uid(AudioDeviceID device) {
    CFStringRef uid = NULL;
    if (!read_property(device, address(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal),
                       sizeof(uid), &uid)) return NULL;
    if (!uid || CFGetTypeID(uid) != CFStringGetTypeID()) {
        if (uid) CFRelease(uid);
        fprintf(stderr, "Audio device returned an invalid UID.\n");
        return NULL;
    }
    return uid;
}

static AudioDeviceID find_device(CFStringRef wanted_uid) {
    AudioObjectPropertyAddress property = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    UInt32 bytes = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &property, 0, NULL, &bytes);
    if (status != noErr || bytes > 4096u * sizeof(AudioDeviceID) || bytes % sizeof(AudioDeviceID)) {
        fprintf(stderr, "Could not enumerate audio devices (%d).\n", (int)status);
        return kAudioObjectUnknown;
    }
    if (bytes == 0) return kAudioObjectUnknown;
    AudioDeviceID *devices = malloc(bytes);
    if (!devices) return kAudioObjectUnknown;
    UInt32 capacity = bytes;
    status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &property, 0, NULL, &bytes, devices);
    AudioDeviceID found = kAudioObjectUnknown;
    if (status == noErr && bytes <= capacity && bytes % sizeof(AudioDeviceID) == 0) {
        for (UInt32 i = 0; i < bytes / sizeof(AudioDeviceID); ++i) {
            CFStringRef uid = device_uid(devices[i]);
            bool matches = uid && CFEqual(uid, wanted_uid);
            if (uid) CFRelease(uid);
            if (matches) { found = devices[i]; break; }
        }
    } else fprintf(stderr, "Audio devices changed during enumeration; retry the probe.\n");
    free(devices);
    return found;
}

static bool stream_count(AudioDeviceID device, AudioObjectPropertyScope scope, UInt32 *count) {
    AudioObjectPropertyAddress property = address(kAudioDevicePropertyStreams, scope);
    UInt32 bytes = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(device, &property, 0, NULL, &bytes);
    if (status != noErr || bytes % sizeof(AudioStreamID) != 0) {
        fprintf(stderr, "Could not inspect device streams (%d).\n", (int)status);
        return false;
    }
    *count = bytes / sizeof(AudioStreamID);
    return true;
}

static bool inspect(AudioDeviceID device) {
    UInt32 input_count = 0, output_count = 0;
    if (!stream_count(device, kAudioObjectPropertyScopeInput, &input_count) ||
        !stream_count(device, kAudioObjectPropertyScopeOutput, &output_count)) return false;
    if (input_count != 0 || output_count != 1) {
        fprintf(stderr, "Expected an output-only prototype with one output stream; found %u input / %u output.\n",
                (unsigned)input_count, (unsigned)output_count);
        return false;
    }
    AudioStreamID stream = kAudioObjectUnknown;
    AudioStreamBasicDescription format = {0};
    Float64 nominal_rate = 0;
    if (!read_property(device, address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), sizeof(stream), &stream) ||
        !read_property(device, address(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal), sizeof(nominal_rate), &nominal_rate) ||
        !read_property(stream, address(kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal), sizeof(format), &format)) return false;
    const AudioFormatFlags expected_flags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian;
    if (nominal_rate != RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE ||
        format.mSampleRate != RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE ||
        format.mFormatID != kAudioFormatLinearPCM || format.mFormatFlags != expected_flags ||
        format.mChannelsPerFrame != RELAY_VIRTUAL_OUTPUT_CHANNELS || format.mBitsPerChannel != 32 ||
        format.mBytesPerFrame != 8 || format.mFramesPerPacket != 1 || format.mBytesPerPacket != 8) {
        fprintf(stderr, "Prototype format is not fixed 48 kHz stereo interleaved Float32 PCM.\n");
        return false;
    }
    printf("%s: device %u, 0 input streams, 1 stereo output stream, 48000 Hz Float32.\n",
           RELAY_VIRTUAL_OUTPUT_NAME, (unsigned)device);
    return true;
}

static CFDataRef read_pcm(AudioDeviceID device, RelayVirtualOutputPCMHeader *header) {
    CFPropertyListRef value = NULL;
    if (!read_property(device, address(RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY, kAudioObjectPropertyScopeGlobal),
                       sizeof(value), &value)) {
        if (value) CFRelease(value);
        fprintf(stderr, "PCM handoff failed. Use the signed probe built with this driver.\n");
        return NULL;
    }
    if (!value || CFGetTypeID(value) != CFDataGetTypeID()) {
        if (value) CFRelease(value);
        fprintf(stderr, "Driver returned a non-data PCM handoff.\n");
        return NULL;
    }
    CFDataRef data = (CFDataRef)value;
    CFIndex length = CFDataGetLength(data);
    if (length < (CFIndex)sizeof(*header)) {
        fprintf(stderr, "Driver returned a truncated PCM header.\n");
        CFRelease(data); return NULL;
    }
    memcpy(header, CFDataGetBytePtr(data), sizeof(*header));
    if (header->version != RELAY_VIRTUAL_OUTPUT_BRIDGE_VERSION ||
        header->sampleRate != RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE ||
        header->channels != RELAY_VIRTUAL_OUTPUT_CHANNELS ||
        header->frameCount > RELAY_VIRTUAL_OUTPUT_MAX_READ_FRAMES ||
        header->firstFrame > UINT64_MAX - header->frameCount ||
        length != (CFIndex)(sizeof(*header) + header->frameCount * RELAY_VIRTUAL_OUTPUT_CHANNELS * sizeof(Float32))) {
        fprintf(stderr, "Driver returned an incompatible or malformed PCM handoff.\n");
        CFRelease(data); return NULL;
    }
    return data;
}

typedef struct Statistics {
    uint64_t frames;
    uint64_t nonzero_samples;
    uint64_t dropped_frames;
    uint64_t generation_changes;
    uint64_t generation;
    uint64_t last_dropped_frames;
    bool have_generation;
    long double energy;
} Statistics;

static bool accumulate(Statistics *stats, CFDataRef data, const RelayVirtualOutputPCMHeader *header) {
    if (stats->have_generation && header->generation != stats->generation) ++stats->generation_changes;
    // Driver drop count is cumulative. A driver restart may reset it; do not
    // underflow or compare it to the previous process's counter in that case.
    if (stats->have_generation) {
        stats->dropped_frames += header->droppedFrames >= stats->last_dropped_frames
            ? header->droppedFrames - stats->last_dropped_frames : header->droppedFrames;
    }
    stats->have_generation = true;
    stats->generation = header->generation;
    stats->last_dropped_frames = header->droppedFrames;
    const UInt8 *samples = CFDataGetBytePtr(data) + sizeof(*header);
    for (UInt32 i = 0; i < header->frameCount * RELAY_VIRTUAL_OUTPUT_CHANNELS; ++i) {
        Float32 sample;
        memcpy(&sample, samples + i * sizeof(sample), sizeof(sample));
        if (!isfinite(sample)) {
            fprintf(stderr, "Driver returned a non-finite PCM value; stopping the probe.\n");
            return false;
        }
        stats->nonzero_samples += sample != 0;
        stats->energy += (long double)sample * sample;
    }
    stats->frames += header->frameCount;
    return true;
}

static bool current_output(AudioDeviceID *device) {
    return read_property(kAudioObjectSystemObject,
                         address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal),
                         sizeof(*device), device);
}

static bool is_relay_default(bool *matches) {
    AudioDeviceID current = kAudioObjectUnknown;
    if (!current_output(&current)) return false;
    CFStringRef uid = device_uid(current);
    if (!uid) return false;
    *matches = CFEqual(uid, CFSTR(RELAY_VIRTUAL_OUTPUT_UID));
    CFRelease(uid);
    return true;
}

static bool set_default(AudioDeviceID device) {
    AudioObjectPropertyAddress property = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
    OSStatus status = AudioObjectSetPropertyData(kAudioObjectSystemObject, &property, 0, NULL, sizeof(device), &device);
    if (status != noErr) fprintf(stderr, "Could not select the default output (%d).\n", (int)status);
    return status == noErr;
}

// A successful HAL write may precede the observable route change. Wait only
// while the old UID is still selected. Even an interrupt during selection must
// allow the pending transition to settle before attempting cleanup.
static bool wait_for_output(CFStringRef expected, CFStringRef old) {
    for (unsigned attempt = 0; attempt < 100; ++attempt) {
        AudioDeviceID device = kAudioObjectUnknown;
        if (!current_output(&device)) return false;
        CFStringRef uid = device_uid(device);
        if (!uid) return false;
        bool ready = CFEqual(uid, expected);
        bool pending = CFEqual(uid, old);
        CFRelease(uid);
        if (ready) return true;
        if (!pending) {
            fprintf(stderr, "Another output was selected during the change. Check Sound settings.\n");
            return false;
        }
        struct timespec delay = {.tv_nsec = 10000000};
        nanosleep(&delay, NULL);
    }
    fprintf(stderr, "Output change timed out. Check the selected device in Sound settings.\n");
    return false;
}

static bool restore_output(CFStringRef previous_uid) {
    bool still_relay = false;
    if (!is_relay_default(&still_relay)) {
        fprintf(stderr, "Could not verify the current output. Check Sound settings and select your usual output.\n");
        return false;
    }
    if (!still_relay) {
        puts("Output changed outside the probe; leaving your current selection untouched.");
        return true;
    }
    AudioDeviceID previous = find_device(previous_uid);
    if (previous == kAudioObjectUnknown) {
        fprintf(stderr, "Previous output is no longer available. Select an available output in Sound settings.\n");
        return false;
    }
    // Recheck after enumeration to reduce the chance of overwriting a user change.
    if (!is_relay_default(&still_relay)) return false;
    if (!still_relay) {
        puts("Output changed outside the probe; leaving your current selection untouched.");
        return true;
    }
    if (!set_default(previous) ||
        !wait_for_output(previous_uid, CFSTR(RELAY_VIRTUAL_OUTPUT_UID))) return false;
    puts("Restored the previous output.");
    return true;
}

static bool monotonic_seconds(double *value) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time) != 0) {
        perror("clock_gettime"); return false;
    }
    *value = (double)time.tv_sec + (double)time.tv_nsec / 1000000000.0;
    return true;
}

static bool observe(AudioDeviceID device, unsigned seconds, bool routed, Statistics *stats) {
    double start = 0;
    if (!monotonic_seconds(&start)) return false;
    while (!stop_signal) {
        double now = 0;
        if (!monotonic_seconds(&now)) return false;
        if (now - start >= seconds) break;
        if (routed) {
            bool still_relay = false;
            if (!is_relay_default(&still_relay)) return false;
            if (!still_relay) {
                puts("Another output was selected; ending the routing experiment.");
                break;
            }
        }
        RelayVirtualOutputPCMHeader header;
        CFDataRef data = read_pcm(device, &header);
        if (!data) return false;
        bool valid = accumulate(stats, data, &header);
        CFRelease(data);
        if (!valid) return false;
        struct timespec delay = {.tv_sec = 0, .tv_nsec = 10000000};
        while (nanosleep(&delay, &delay) != 0 && errno == EINTR && !stop_signal) {}
    }
    return true;
}

static void usage(const char *name) {
    fprintf(stderr, "Usage: %s --inspect | --observe SECONDS | --route SECONDS\n"
            "  SECONDS: integer 1–60. No PCM is written to disk.\n"
            "  --inspect: inspect the installed output-only device; no route change.\n"
            "  --observe: read bounded PCM statistics; no route change.\n"
            "  --route: temporarily select Relay as default output, then restore it.\n"
            "  The prototype has no speaker output: --route temporarily silences local audio.\n"
            "  SIGINT/SIGTERM request cleanup. A crash or SIGKILL can leave Relay selected.\n",
            name);
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--help") == 0) { usage(argv[0]); return 0; }
    bool inspecting = argc == 2 && strcmp(argv[1], "--inspect") == 0;
    bool routing = argc == 3 && strcmp(argv[1], "--route") == 0;
    bool observing = argc == 3 && strcmp(argv[1], "--observe") == 0;
    if (!inspecting && !routing && !observing) { usage(argv[0]); return 2; }
    unsigned duration = 0;
    if (!inspecting) {
        char *end = NULL;
        errno = 0;
        unsigned long value = strtoul(argv[2], &end, 10);
        if (errno || argv[2][0] < '0' || argv[2][0] > '9' || *end || value < 1 || value > 60) {
            usage(argv[0]); return 2;
        }
        duration = (unsigned)value;
    }
    AudioDeviceID device = find_device(CFSTR(RELAY_VIRTUAL_OUTPUT_UID));
    if (device == kAudioObjectUnknown) {
        fprintf(stderr, "Relay Output (Prototype) is not installed or available. No output was changed.\n");
        return 1;
    }
    if (!inspect(device)) return 1;
    if (inspecting) return 0;

    struct sigaction action = {0};
    action.sa_handler = stop_handler;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGINT, &action, NULL) != 0 || sigaction(SIGTERM, &action, NULL) != 0 ||
        sigaction(SIGHUP, &action, NULL) != 0 || signal(SIGPIPE, SIG_IGN) == SIG_ERR) {
        perror("sigaction"); return 1;
    }

    Statistics stats = {0};
    // Authentication and ABI validation occur before any routing change.
    // Drain a bounded startup backlog without counting it as this observation.
    for (unsigned i = 0; i < 8 && !stop_signal; ++i) {
        RelayVirtualOutputPCMHeader header;
        CFDataRef data = read_pcm(device, &header);
        if (!data) return 1;
        CFRelease(data);
        stats.generation = header.generation;
        stats.last_dropped_frames = header.droppedFrames;
        stats.have_generation = true;
        if (header.frameCount == 0) break;
    }
    if (stop_signal) return 128 + stop_signal;

    CFStringRef previous_uid = NULL;
    bool route_attempted = false;
    bool success = true;
    if (routing) {
        AudioDeviceID previous = kAudioObjectUnknown;
        if (!current_output(&previous)) return 1;
        previous_uid = device_uid(previous);
        if (!previous_uid) return 1;
        if (CFEqual(previous_uid, CFSTR(RELAY_VIRTUAL_OUTPUT_UID))) {
            fprintf(stderr, "Relay is already the default output. Select your normal output first, or use --observe.\n");
            CFRelease(previous_uid); return 1;
        }
        if (!stop_signal) {
            // Set before the call: a partial/failing transition still gets a
            // conditional cleanup attempt, which never overwrites another route.
            route_attempted = true;
            success = set_default(device) && wait_for_output(CFSTR(RELAY_VIRTUAL_OUTPUT_UID), previous_uid);
            if (success) puts("Temporary Relay output selected. Play a short clip; local speakers are silent during this probe.");
        }
    }
    if (success && !stop_signal) success = observe(device, duration, routing, &stats);
    if (route_attempted && !restore_output(previous_uid)) {
        fprintf(stderr, "Select your usual output in System Settings > Sound.\n");
        success = false;
    }
    if (previous_uid) CFRelease(previous_uid);

    long double rms = stats.frames ? sqrtl(stats.energy / (stats.frames * (long double)RELAY_VIRTUAL_OUTPUT_CHANNELS)) : 0;
    printf("PCM frames=%" PRIu64 ", nonzero samples=%" PRIu64 ", RMS=%.8Lf, driver-dropped frames=%" PRIu64
           ", generation changes=%" PRIu64 ".\n", stats.frames, stats.nonzero_samples, rms,
           stats.dropped_frames, stats.generation_changes);
    puts("These are driver handoff measurements, not iPhone playback or end-to-end latency measurements.");
    if (stop_signal) return 128 + stop_signal;
    if (success && !stats.frames) {
        fprintf(stderr, "No frames reached the probe. Check the player’s output and retry with a clip playing.\n");
        return 1;
    }
    if (success && !stats.nonzero_samples)
        fprintf(stderr, "Frames arrived but contained only silence. Verify with a non-silent clip.\n");
    return success ? 0 : 1;
}
