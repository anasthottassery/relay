// Offline contract tests: calls the plug-in interface directly. This does not
// load coreaudiod, install a driver, change routing, or prove OS enumeration.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "RelayVirtualOutputBridge.h"

extern void *RelayVirtualOutput_Create(CFAllocatorRef allocator, CFUUIDRef typeID);

enum { Plugin = 1, Box = 2, Device = 3, Stream = 4, Client = 42 };
static AudioServerPlugInDriverRef driver;
static unsigned assertions;
static unsigned cases;
static unsigned authorizations;

#define CHECK(expression) do { \
    ++assertions; \
    if (!(expression)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #expression); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

// Production links a separate code-signature verifier. This harness controls
// authorization deterministically and also verifies every drain calls it.
bool RelayVirtualOutputAuthorizeClient(pid_t pid) {
    ++authorizations;
    return pid == getpid();
}

static OSStatus changed(AudioServerPlugInHostRef host, AudioObjectID object,
                        UInt32 count, const AudioObjectPropertyAddress *addresses) {
    (void)host; (void)object; (void)count; (void)addresses;
    return noErr;
}
static OSStatus copy_storage(AudioServerPlugInHostRef host, CFStringRef key,
                             CFPropertyListRef *value) {
    (void)host; (void)key;
    *value = NULL;
    return kAudioHardwareUnknownPropertyError;
}
static OSStatus write_storage(AudioServerPlugInHostRef host, CFStringRef key,
                              CFPropertyListRef value) {
    (void)host; (void)key; (void)value;
    return noErr;
}
static OSStatus delete_storage(AudioServerPlugInHostRef host, CFStringRef key) {
    (void)host; (void)key;
    return noErr;
}
static OSStatus request_change(AudioServerPlugInHostRef host, AudioObjectID object,
                               UInt64 action, void *info) {
    (void)host; (void)object; (void)action; (void)info;
    // The prototype has no dynamic format negotiation.
    return kAudioHardwareUnsupportedOperationError;
}
static const AudioServerPlugInHostInterface host = {
    changed, copy_storage, write_storage, delete_storage, request_change
};

static AudioObjectPropertyAddress address(AudioObjectPropertySelector selector,
                                           AudioObjectPropertyScope scope) {
    return (AudioObjectPropertyAddress){selector, scope, kAudioObjectPropertyElementMain};
}
static UInt32 size_of(AudioObjectID object, AudioObjectPropertySelector selector,
                      AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress a = address(selector, scope);
    UInt32 size = UINT32_MAX;
    CHECK((*driver)->GetPropertyDataSize(driver, object, getpid(), &a, 0, NULL, &size) == noErr);
    return size;
}
static void get(AudioObjectID object, AudioObjectPropertySelector selector,
                AudioObjectPropertyScope scope, UInt32 size, void *value) {
    AudioObjectPropertyAddress a = address(selector, scope);
    UInt32 used = UINT32_MAX;
    CHECK((*driver)->GetPropertyData(driver, object, getpid(), &a, 0, NULL, size, &used, value) == noErr);
    CHECK(used == size);
}
static UInt32 scalar(AudioObjectID object, AudioObjectPropertySelector selector,
                      AudioObjectPropertyScope scope) {
    UInt32 value = UINT32_MAX;
    get(object, selector, scope, sizeof(value), &value);
    return value;
}
static CFDataRef drain(RelayVirtualOutputPCMHeader *header) {
    AudioObjectPropertyAddress a = address(RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY, kAudioObjectPropertyScopeGlobal);
    CFDataRef data = NULL;
    UInt32 used = 0;
    unsigned before = authorizations;
    CHECK((*driver)->GetPropertyData(driver, Device, getpid(), &a, 0, NULL,
                                     sizeof(data), &used, &data) == noErr);
    CHECK(authorizations == before + 1);
    CHECK(used == sizeof(data));
    CHECK(data != NULL && CFGetTypeID(data) == CFDataGetTypeID());
    CHECK(CFDataGetLength(data) >= (CFIndex)sizeof(*header));
    memcpy(header, CFDataGetBytePtr(data), sizeof(*header));
    CHECK(header->version == RELAY_VIRTUAL_OUTPUT_BRIDGE_VERSION);
    CHECK(header->sampleRate == RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE);
    CHECK(header->channels == RELAY_VIRTUAL_OUTPUT_CHANNELS);
    CHECK(header->frameCount <= RELAY_VIRTUAL_OUTPUT_MAX_READ_FRAMES);
    CHECK(CFDataGetLength(data) == (CFIndex)(sizeof(*header) + header->frameCount * 2u * sizeof(float)));
    return data;
}
static void assert_payload(CFDataRef data, const RelayVirtualOutputPCMHeader *header) {
    const UInt8 *payload = CFDataGetBytePtr(data) + sizeof(*header);
    for (uint32_t i = 0; i < header->frameCount; ++i) {
        float samples[2];
        memcpy(samples, payload + i * sizeof(samples), sizeof(samples));
        CHECK(samples[0] == (float)(header->firstFrame + i));
        CHECK(samples[1] == -(float)(header->firstFrame + i));
    }
}
static OSStatus write_frames(uint64_t firstFrame, uint32_t count) {
    CHECK(count <= 4096);
    float samples[4096 * 2];
    for (uint32_t i = 0; i < count; ++i) {
        samples[i * 2] = (float)(firstFrame + i);
        samples[i * 2 + 1] = -(float)(firstFrame + i);
    }
    AudioServerPlugInIOCycleInfo cycle = {0};
    cycle.mOutputTime.mSampleTime = (Float64)firstFrame;
    cycle.mOutputTime.mFlags = kAudioTimeStampSampleTimeValid;
    return (*driver)->DoIOOperation(driver, Device, Stream, Client,
        kAudioServerPlugInIOOperationWriteMix, count, &cycle, samples, NULL);
}
static void start(void) { CHECK((*driver)->StartIO(driver, Device, Client) == noErr); }
static void stop(void) { CHECK((*driver)->StopIO(driver, Device, Client) == noErr); }

static void test_factory_and_reference_lifecycle(void) {
    CFUUIDRef unknown = CFUUIDCreate(NULL);
    CHECK(unknown != NULL);
    CHECK(RelayVirtualOutput_Create(NULL, unknown) == NULL);
    driver = RelayVirtualOutput_Create(NULL, kAudioServerPlugInTypeUUID);
    CHECK(driver != NULL && *driver != NULL);
    void *queried = NULL;
    CHECK((*driver)->QueryInterface(driver, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &queried) == S_OK);
    CHECK(queried == driver);
    CHECK((*driver)->Release(driver) > 0);
    CHECK((*driver)->AddRef(driver) > 1);
    CHECK((*driver)->Release(driver) > 0);
    queried = NULL;
    CHECK((*driver)->QueryInterface(driver, CFUUIDGetUUIDBytes(unknown), &queried) != S_OK);
    CHECK(queried == NULL);
    CFRelease(unknown);
    CHECK((*driver)->Initialize(driver, &host) == noErr);
    AudioServerPlugInClientInfo client = {Client, getpid(), true, CFSTR("mdat.Relay.VirtualOutputTests")};
    CHECK((*driver)->AddDeviceClient(driver, Device, &client) == noErr);
}

static void test_enumeration_is_acquired_output_only(void) {
    AudioObjectID id = kAudioObjectUnknown;
    CHECK(size_of(Plugin, kAudioPlugInPropertyBoxList, kAudioObjectPropertyScopeGlobal) == sizeof(id));
    get(Plugin, kAudioPlugInPropertyBoxList, kAudioObjectPropertyScopeGlobal, sizeof(id), &id);
    CHECK(id == Box);
    CHECK(scalar(Box, kAudioBoxPropertyAcquired, kAudioObjectPropertyScopeGlobal) == 1);
    get(Box, kAudioBoxPropertyDeviceList, kAudioObjectPropertyScopeGlobal, sizeof(id), &id);
    CHECK(id == Device);
    get(Plugin, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, sizeof(id), &id);
    CHECK(id == Device);
    CHECK(size_of(Device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput) == 0);
    CHECK(size_of(Device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput) == sizeof(id));
    get(Device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, sizeof(id), &id);
    CHECK(id == Stream);
    CHECK(scalar(Stream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 0);
    CHECK(scalar(Device, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal) == 1);
    CHECK(scalar(Device, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 1);
    CHECK(scalar(Device, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 0);
    CFStringRef uid = NULL;
    get(Device, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, sizeof(uid), &uid);
    CHECK(uid != NULL && CFEqual(uid, CFSTR(RELAY_VIRTUAL_OUTPUT_UID)));
    CFRelease(uid);
    AudioServerPlugInCustomPropertyInfo custom;
    get(Device, kAudioObjectPropertyCustomPropertyInfoList, kAudioObjectPropertyScopeGlobal,
        sizeof(custom), &custom);
    CHECK(custom.mSelector == RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY);
    CHECK(custom.mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFPropertyList);
    CHECK(custom.mQualifierDataType == kAudioServerPlugInCustomPropertyDataTypeNone);
}

static void test_fixed_format_cannot_be_changed_to_an_incompatible_format(void) {
    AudioStreamBasicDescription format = {0};
    get(Stream, kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal,
        sizeof(format), &format);
    CHECK(format.mSampleRate == 48000 && format.mChannelsPerFrame == 2);
    CHECK(format.mFormatID == kAudioFormatLinearPCM);
    CHECK((format.mFormatFlags & kAudioFormatFlagIsFloat) != 0);
    CHECK((format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0);
    CHECK(format.mBytesPerFrame == 8 && format.mBitsPerChannel == 32);
    AudioObjectPropertyAddress a = address(kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal);
    format.mSampleRate = 44100;
    CHECK((*driver)->SetPropertyData(driver, Stream, getpid(), &a, 0, NULL,
                                     sizeof(format), &format) != noErr);
    Float64 rate = 44100;
    a = address(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    CHECK((*driver)->SetPropertyData(driver, Device, getpid(), &a, 0, NULL,
                                     sizeof(rate), &rate) != noErr);
    rate = 0;
    get(Device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, sizeof(rate), &rate);
    CHECK(rate == 48000);
}

static void test_property_boundaries_and_scope(void) {
    AudioObjectPropertyAddress a = address(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    UInt32 used = 0;
    unsigned char bytes[sizeof(Float64)] = {0};
    CHECK((*driver)->GetPropertyData(driver, Device, getpid(), &a, 0, NULL,
                                     sizeof(Float64) - 1, &used, bytes) == kAudioHardwareBadPropertySizeError);
    a.mElement = 999;
    CHECK(!(*driver)->HasProperty(driver, Device, getpid(), &a));
    a = address(RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY, kAudioObjectPropertyScopeInput);
    CHECK(!(*driver)->HasProperty(driver, Device, getpid(), &a));
    a = address(RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY, kAudioObjectPropertyScopeGlobal);
    CFDataRef data = NULL;
    CHECK((*driver)->GetPropertyData(driver, Device, getpid(), &a, 0, NULL,
                                     sizeof(data) - 1, &used, &data) == kAudioHardwareBadPropertySizeError);
    CHECK(data == NULL);
    a = address((AudioObjectPropertySelector)0x62616421, kAudioObjectPropertyScopeGlobal);
    CHECK(!(*driver)->HasProperty(driver, Device, getpid(), &a));
    CHECK((*driver)->GetPropertyDataSize(driver, Device, getpid(), &a, 0, NULL, &used) != noErr);
    CHECK((*driver)->GetPropertyDataSize(driver, 999, getpid(), &a, 0, NULL, &used) != noErr);
}

static void test_only_output_write_operation_is_advertised(void) {
    Boolean willDo = false, inPlace = false;
    CHECK((*driver)->WillDoIOOperation(driver, Device, Client, kAudioServerPlugInIOOperationWriteMix,
                                      &willDo, &inPlace) == noErr);
    CHECK(willDo && inPlace);
    willDo = true;
    CHECK((*driver)->WillDoIOOperation(driver, Device, Client, kAudioServerPlugInIOOperationReadInput,
                                      &willDo, &inPlace) == noErr);
    CHECK(!willDo);
}

static void test_exact_pcm_and_unauthorized_reader_cannot_consume(void) {
    start();
    CHECK(write_frames(0, 480) == noErr);
    AudioObjectPropertyAddress a = address(RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY, kAudioObjectPropertyScopeGlobal);
    CFDataRef data = NULL;
    UInt32 used = 0;
    unsigned before = authorizations;
    CHECK((*driver)->GetPropertyData(driver, Device, getpid() + 1, &a, 0, NULL,
                                     sizeof(data), &used, &data) != noErr);
    CHECK(authorizations == before + 1);
    CHECK(data == NULL);
    RelayVirtualOutputPCMHeader header;
    data = drain(&header);
    CHECK(header.frameCount == 480 && header.firstFrame == 0 && header.generation > 0);
    assert_payload(data, &header);
    CFRelease(data);
    data = drain(&header);
    CHECK(header.frameCount == 0);
    CFRelease(data);
    stop();
}

static void test_restart_discards_previous_generation_audio(void) {
    RelayVirtualOutputPCMHeader header;
    start();
    CHECK(write_frames(0, 480) == noErr);
    CFDataRef data = drain(&header);
    uint64_t oldGeneration = header.generation;
    CFRelease(data);
    CHECK(write_frames(480, 480) == noErr);
    stop();
    start();
    data = drain(&header);
    CHECK(header.generation > oldGeneration);
    CHECK(header.frameCount == 0);
    CFRelease(data);
    CHECK(write_frames(0, 480) == noErr);
    data = drain(&header);
    CHECK(header.frameCount == 480 && header.firstFrame == 0);
    assert_payload(data, &header);
    CFRelease(data);
    stop();
}

static void test_buffer_capacity_and_overflow_recovery_stay_bounded(void) {
    start();
    RelayVirtualOutputPCMHeader header;
    CFDataRef data = drain(&header);
    uint64_t initialDrops = header.droppedFrames;
    CFRelease(data);
    // Intentionally overwhelm finite storage without assuming its exact capacity.
    for (uint64_t first = 0; first < 65536; first += 1024) {
        CHECK(write_frames(first, 1024) == noErr);
    }
    uint64_t drained = 0;
    uint64_t drops = 0;
    for (unsigned read = 0; read < 64; ++read) {
        data = drain(&header);
        drops = header.droppedFrames;
        assert_payload(data, &header);
        drained += header.frameCount;
        CFRelease(data);
        if (header.frameCount == 0) break;
    }
    CHECK(drained > 0 && drained < 65536);
    CHECK(drops > initialDrops);
    CHECK(drained + drops - initialDrops == 65536);
    CHECK(header.frameCount == 0);
    CHECK(write_frames(65536, 480) == noErr);
    data = drain(&header);
    CHECK(header.frameCount == 480 && header.firstFrame == 65536);
    assert_payload(data, &header);
    CFRelease(data);
    stop();
}

static void test_uid_translation_and_filtered_children(void) {
    AudioObjectPropertyAddress a = address(kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal);
    CFStringRef uid = CFSTR(RELAY_VIRTUAL_OUTPUT_UID);
    AudioObjectID result = 0;
    UInt32 used = 0;
    CHECK((*driver)->GetPropertyData(driver, Plugin, getpid(), &a, sizeof(uid), &uid,
                                     sizeof(result), &used, &result) == noErr);
    CHECK(result == Device && used == sizeof(result));
    uid = CFSTR("some.other.output");
    CHECK((*driver)->GetPropertyData(driver, Plugin, getpid(), &a, sizeof(uid), &uid,
                                     sizeof(result), &used, &result) == noErr);
    CHECK(result == kAudioObjectUnknown);
    a = address(kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal);
    AudioClassID filter = kAudioDeviceClassID;
    CHECK((*driver)->GetPropertyData(driver, Plugin, getpid(), &a, sizeof(filter), &filter,
                                     sizeof(result), &used, &result) == noErr);
    CHECK(result == Device && used == sizeof(result));
    filter = kAudioStreamClassID;
    CHECK((*driver)->GetPropertyDataSize(driver, Plugin, getpid(), &a, sizeof(filter), &filter, &used) == noErr);
    CHECK(used == 0);
}

static void test_wrap_and_gap_at_read_boundary(void) {
    start();
    RelayVirtualOutputPCMHeader header;
    CFDataRef data = drain(&header);
    uint64_t drops = header.droppedFrames;
    CFRelease(data);
    // Leave 384 frames free, drop one whole block, then admit a block that
    // wraps across the end of the ring while pre-gap audio is still queued.
    for (unsigned i = 0; i < 4; ++i) CHECK(write_frames(i * 4000, 4000) == noErr);
    CHECK(write_frames(16000, 480) == noErr);
    data = drain(&header);
    CHECK(header.frameCount == 4096 && header.firstFrame == 0);
    assert_payload(data, &header);
    CFRelease(data);
    CHECK(write_frames(16480, 480) == noErr);
    uint64_t next = 4096;
    while (next < 16000) {
        data = drain(&header);
        CHECK(header.firstFrame == next && header.frameCount > 0);
        next += header.frameCount;
        CHECK(next <= 16000 && header.droppedFrames == drops + 480);
        assert_payload(data, &header);
        CFRelease(data);
    }
    data = drain(&header);
    CHECK(header.firstFrame == 16480 && header.frameCount == 480);
    assert_payload(data, &header);
    CFRelease(data);
    stop();
}

static void test_shared_clock_and_final_stop(void) {
    RelayVirtualOutputPCMHeader header;
    CHECK(write_frames(0, 32) != noErr);
    start();
    CHECK(write_frames(0, 32) == noErr);
    CHECK((*driver)->StartIO(driver, Device, Client + 1) == noErr);
    stop();
    CHECK(scalar(Device, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 1);
    CFDataRef data = drain(&header);
    CHECK(header.frameCount == 32);
    CFRelease(data);
    CHECK(write_frames(32, 32) == noErr);
    CHECK((*driver)->StopIO(driver, Device, Client + 1) == noErr);
    CHECK(scalar(Device, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 0);
    data = drain(&header);
    CHECK(header.frameCount == 0);
    CFRelease(data);
    CHECK((*driver)->StopIO(driver, Device, Client) != noErr);
}

static void test_zero_timestamp_is_monotonic_and_restart_changes_seed(void) {
    start();
    Float64 sample1 = -1, sample2 = -1;
    UInt64 host1 = 0, host2 = 0, seed1 = 0, seed2 = 0;
    CHECK((*driver)->GetZeroTimeStamp(driver, Device, Client, &sample1, &host1, &seed1) == noErr);
    UInt32 period = scalar(Device, kAudioDevicePropertyZeroTimeStampPeriod, kAudioObjectPropertyScopeGlobal);
    CHECK(period >= 10923 && period <= 24000);
    struct timespec interval = {0, (long)(1e9 * period / 48000) + 20000000L};
    nanosleep(&interval, NULL);
    CHECK((*driver)->GetZeroTimeStamp(driver, Device, Client, &sample2, &host2, &seed2) == noErr);
    CHECK(sample2 >= sample1 + period && host2 > host1 && seed2 == seed1);
    CHECK(isfinite(sample1) && isfinite(sample2));
    stop();
    start();
    CHECK((*driver)->GetZeroTimeStamp(driver, Device, Client, &sample2, &host2, &seed2) == noErr);
    CHECK(seed2 != seed1);
    stop();
}

static void run(const char *name, void (*test)(void)) {
    test();
    ++cases;
    printf("PASS %s\n", name);
}

int main(void) {
    run("factory and interface lifecycle", test_factory_and_reference_lifecycle);
    run("acquired output-only device enumeration", test_enumeration_is_acquired_output_only);
    run("fixed PCM format", test_fixed_format_cannot_be_changed_to_an_incompatible_format);
    run("property sizes and scopes", test_property_boundaries_and_scope);
    run("output-only IO operations", test_only_output_write_operation_is_advertised);
    run("exact PCM and unauthorized drain rejection", test_exact_pcm_and_unauthorized_reader_cannot_consume);
    run("fresh generation on restart", test_restart_discards_previous_generation_audio);
    run("bounded overflow and recovery", test_buffer_capacity_and_overflow_recovery_stay_bounded);
    run("UID translation and child class filters", test_uid_translation_and_filtered_children);
    run("wrap with an internal discontinuity", test_wrap_and_gap_at_read_boundary);
    run("concurrent clients and final stop", test_shared_clock_and_final_stop);
    run("monotonic clock and fresh seed", test_zero_timestamp_is_monotonic_and_restart_changes_seed);
    AudioServerPlugInClientInfo client = {Client, getpid(), true, CFSTR("mdat.Relay.VirtualOutputTests")};
    CHECK((*driver)->RemoveDeviceClient(driver, Device, &client) == noErr);
    (*driver)->Release(driver);
    printf("%u driver contract tests passed (%u assertions). No HAL installation or route changes.\n", cases, assertions);
    return EXIT_SUCCESS;
}
