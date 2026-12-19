// Output-only AudioServerPlugIn. See docs/architecture/virtual-output-prototype.md.
// Interface structure follows Apple's NullAudio sample (APPLE-SAMPLE-LICENSE.txt).
#include "RelayVirtualOutputBridge.h"
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

typedef AudioServerPlugInDriverRef Driver;
typedef AudioObjectPropertyAddress Address;
enum { Plugin = kAudioObjectPlugInObject, Box, Device, Stream };
enum { Capacity = 16384, ClockPeriod = 16384 };
typedef struct { Float32 samples[RELAY_VIRTUAL_OUTPUT_CHANNELS]; } Frame;
_Static_assert(sizeof(Frame) == 8, "Expected packed stereo Float32");
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Audio counters must be lock-free");

static AudioServerPlugInDriverInterface methods;
static AudioServerPlugInDriverInterface *interfacePointer = &methods;
static Driver const driver = &interfacePointer;
static _Atomic UInt32 references = 1;
static pthread_mutex_t control = PTHREAD_MUTEX_INITIALIZER;
static _Atomic UInt32 running;
static _Atomic uint64_t generation, anchor;
static double ticksPerPeriod;

// HAL serializes WriteMix for this one stream. The producer publishes complete
// frames with release. Only the reader moves consumed while I/O is running.
// Frame ordinals include dropped blocks so a read never joins disjoint audio.
static Frame ring[Capacity];
static uint64_t ordinal[Capacity], nextFrame;
static _Atomic uint64_t published, consumed, dropped;

static void writeMix(const void *buffer, UInt32 count) {
    uint64_t first = nextFrame;
    nextFrame += count;
    uint64_t tail = atomic_load_explicit(&published, memory_order_relaxed);
    uint64_t head = atomic_load_explicit(&consumed, memory_order_acquire);
    if (count > Capacity - (tail - head)) {
        atomic_fetch_add_explicit(&dropped, count, memory_order_relaxed);
        return;
    }
    size_t position = tail % Capacity;
    size_t prefix = count < Capacity - position ? count : Capacity - position;
    memcpy(ring + position, buffer, prefix * sizeof(Frame));
    if (prefix < count)
        memcpy(ring, (const UInt8 *)buffer + prefix * sizeof(Frame), (count - prefix) * sizeof(Frame));
    for (UInt32 i = 0; i < count; ++i) ordinal[(tail + i) % Capacity] = first + i;
    atomic_store_explicit(&published, tail + count, memory_order_release);
}

// Property calls run off the audio thread. Serialize readers with first start
// and last stop. Advance the cursor only after a successful, authorized copy.
static OSStatus copyPCM(pid_t pid, void *out) {
    if (!RelayVirtualOutputAuthorizeClient(pid)) return kAudioDevicePermissionsError;
    pthread_mutex_lock(&control);
    uint64_t head = atomic_load_explicit(&consumed, memory_order_relaxed);
    uint64_t tail = atomic_load_explicit(&published, memory_order_acquire);
    uint64_t first = head == tail ? 0 : ordinal[head % Capacity];
    UInt32 count = 0;
    while (head + count < tail && count < RELAY_VIRTUAL_OUTPUT_MAX_READ_FRAMES &&
           ordinal[(head + count) % Capacity] == first + count) ++count;
    RelayVirtualOutputPCMHeader header = {
        RELAY_VIRTUAL_OUTPUT_BRIDGE_VERSION, RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE,
        RELAY_VIRTUAL_OUTPUT_CHANNELS, count, generation, first, dropped
    };
    CFIndex length = sizeof(header) + count * sizeof(Frame);
    CFMutableDataRef data = CFDataCreateMutable(NULL, length);
    if (data) {
        CFDataSetLength(data, length);
        UInt8 *bytes = CFDataGetMutableBytePtr(data);
        memcpy(bytes, &header, sizeof(header));
        size_t position = head % Capacity;
        size_t prefix = count < Capacity - position ? count : Capacity - position;
        memcpy(bytes + sizeof(header), ring + position, prefix * sizeof(Frame));
        if (prefix < count)
            memcpy(bytes + sizeof(header) + prefix * sizeof(Frame), ring, (count - prefix) * sizeof(Frame));
        memcpy(out, &data, sizeof(data));
        atomic_store_explicit(&consumed, head + count, memory_order_release);
    }
    pthread_mutex_unlock(&control);
    return data ? noErr : kAudioHardwareUnspecifiedError;
}

static OSStatus start(Driver d, AudioObjectID object, UInt32 client) {
    (void)client;
    if (d != driver || object != Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&control);
    OSStatus status = noErr;
    if (running == UINT32_MAX) status = kAudioHardwareIllegalOperationError;
    else {
        // HAL starts the mix thread after first StartIO, and quiesces it
        // before the matching final StopIO. Additional clients share one clock.
        if (running == 0) {
            nextFrame = 0;
            published = consumed = 0;
            anchor = mach_absolute_time();
            ++generation;
        }
        ++running;
    }
    pthread_mutex_unlock(&control);
    return status;
}

static OSStatus stop(Driver d, AudioObjectID object, UInt32 client) {
    (void)client;
    if (d != driver || object != Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&control);
    OSStatus status = noErr;
    if (running == 0) status = kAudioHardwareIllegalOperationError;
    else if (--running == 0) {
        consumed = atomic_load(&published);
        memset(ring, 0, sizeof(ring));
    }
    pthread_mutex_unlock(&control);
    return status;
}

static OSStatus timestamp(Driver d, AudioObjectID object, UInt32 client,
                          Float64 *sample, UInt64 *host, UInt64 *seed) {
    (void)client;
    if (d != driver || object != Device) return kAudioHardwareBadObjectError;
    if (!sample || !host || !seed || !running) return kAudioHardwareIllegalOperationError;
    uint64_t initial = anchor;
    double periods = floor((mach_absolute_time() - initial) / ticksPerPeriod);
    *sample = periods * ClockPeriod;
    *host = initial + (UInt64)(periods * ticksPerPeriod);
    *seed = generation;
    return noErr;
}

static OSStatus willDo(Driver d, AudioObjectID object, UInt32 client, UInt32 operation,
                       Boolean *enabled, Boolean *inPlace) {
    (void)client;
    if (d != driver || object != Device) return kAudioHardwareBadObjectError;
    if (enabled) *enabled = operation == kAudioServerPlugInIOOperationWriteMix;
    if (inPlace) *inPlace = true;
    return noErr;
}

static OSStatus boundary(Driver d, AudioObjectID object, UInt32 client, UInt32 operation,
                         UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) {
    (void)client; (void)operation; (void)frames; (void)cycle;
    return d == driver && object == Device ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus process(Driver d, AudioObjectID object, AudioObjectID stream, UInt32 client,
                        UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle,
                        void *main, void *secondary) {
    (void)client; (void)cycle; (void)secondary;
    if (d != driver || object != Device || stream != Stream) return kAudioHardwareBadObjectError;
    if (operation != kAudioServerPlugInIOOperationWriteMix) return kAudioHardwareUnsupportedOperationError;
    if (!running || (frames && !main)) return kAudioHardwareIllegalOperationError;
    if (frames) writeMix(main, frames);
    return noErr;
}

static const AudioStreamBasicDescription format = {
    .mSampleRate = RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE, .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = sizeof(Frame), .mFramesPerPacket = 1, .mBytesPerFrame = sizeof(Frame),
    .mChannelsPerFrame = RELAY_VIRTUAL_OUTPUT_CHANNELS, .mBitsPerChannel = 32
};
static const AudioValueRange rate = {RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE, RELAY_VIRTUAL_OUTPUT_SAMPLE_RATE};
static const AudioClassID classes[] = {
    0, kAudioPlugInClassID, kAudioBoxClassID, kAudioDeviceClassID, kAudioStreamClassID
};

typedef struct {
    UInt32 capacity;
    UInt32 *size;
    void *destination; // NULL for discovery and size queries
} Result;

static OSStatus sendBytes(Result result, const void *bytes, UInt32 length) {
    if (result.destination && length > result.capacity) return kAudioHardwareBadPropertySizeError;
    if (result.destination && length) memcpy(result.destination, bytes, length);
    *result.size = length;
    return noErr;
}

static OSStatus scalar(Result result, UInt32 value) {
    return sendBytes(result, &value, sizeof(value));
}

static OSStatus string(Result result, CFStringRef value) {
    OSStatus status = sendBytes(result, &value, sizeof(value));
    if (status == noErr && result.destination) CFRetain(value);
    return status;
}

static OSStatus owned(Result result, AudioObjectID owner, bool input, UInt32 length, const void *qualifier) {
    if (length % sizeof(AudioClassID) || (length && !qualifier)) return kAudioHardwareBadPropertySizeError;
    AudioObjectID list[2];
    UInt32 count = 0;
    for (AudioObjectID id = Box; id <= Stream; ++id) {
        if (input || (id == Stream ? Device : Plugin) != owner) continue;
        bool include = !length;
        for (UInt32 offset = 0; offset < length && !include; offset += sizeof(AudioClassID)) {
            AudioClassID filter;
            memcpy(&filter, (const UInt8 *)qualifier + offset, sizeof(filter));
            include = filter == kAudioObjectClassID || filter == classes[id];
        }
        if (include) list[count++] = id;
    }
    return sendBytes(result, list, count * sizeof(list[0]));
}

static OSStatus property(Driver d, AudioObjectID object, pid_t pid, const Address *a,
                         UInt32 length, const void *qualifier, Result result) {
    if (d != driver || object < Plugin || object > Stream) return kAudioHardwareBadObjectError;
    if (!a || !result.size) return kAudioHardwareIllegalOperationError;
    *result.size = 0;
    if (a->mElement != kAudioObjectPropertyElementMain) return kAudioHardwareUnknownPropertyError;
    bool input = a->mScope == kAudioObjectPropertyScopeInput;
    bool output = a->mScope == kAudioObjectPropertyScopeOutput;
    bool global = a->mScope == kAudioObjectPropertyScopeGlobal;
    if (!global && (object != Device || !(input || output))) return kAudioHardwareUnknownPropertyError;
    AudioObjectPropertySelector key = a->mSelector;
    if (key == kAudioObjectPropertyOwnedObjects) return owned(result, object, input, length, qualifier);
    if (object == Device) {
        switch (key) {
            case kAudioDevicePropertyStreams:
                return input ? sendBytes(result, NULL, 0) : scalar(result, Stream);
            case kAudioObjectPropertyControlList:
                return sendBytes(result, NULL, 0);
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                return scalar(result, output);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
                return scalar(result, 0);
            case kAudioDevicePropertyPreferredChannelsForStereo: {
                const UInt32 pair[] = {1, 2};
                if (output) return sendBytes(result, pair, sizeof(pair));
                return kAudioHardwareUnknownPropertyError;
            }
        }
    }
    if (!global) return kAudioHardwareUnknownPropertyError;
    switch (key) {
        case kAudioObjectPropertyBaseClass: return scalar(result, kAudioObjectClassID);
        case kAudioObjectPropertyClass: return scalar(result, classes[object]);
        case kAudioObjectPropertyOwner:
            return scalar(result, object == Plugin ? kAudioObjectUnknown : object == Stream ? Device : Plugin);
        case kAudioObjectPropertyManufacturer: return string(result, CFSTR("Relay"));
        case kAudioObjectPropertyName: return string(result, CFSTR(RELAY_VIRTUAL_OUTPUT_NAME));
        case kAudioObjectPropertyModelName: return string(result, CFSTR("Relay Virtual Output"));
    }

    if (object == Plugin) {
        switch (key) {
            case kAudioPlugInPropertyBundleID: return string(result, CFSTR("mdat.Relay.VirtualOutput.prototype"));
            case kAudioPlugInPropertyResourceBundle: return string(result, CFSTR(""));
            case kAudioPlugInPropertyBoxList: return scalar(result, Box);
            case kAudioPlugInPropertyDeviceList: return scalar(result, Device);
            case kAudioPlugInPropertyTranslateUIDToDevice:
            case kAudioPlugInPropertyTranslateUIDToBox: {
                if (!result.destination) return scalar(result, kAudioObjectUnknown);
                CFStringRef uid;
                if (!qualifier || length != sizeof(uid)) return kAudioHardwareBadPropertySizeError;
                memcpy(&uid, qualifier, sizeof(uid));
                bool box = key == kAudioPlugInPropertyTranslateUIDToBox;
                CFStringRef expected = box ? CFSTR(RELAY_VIRTUAL_OUTPUT_UID ".box") : CFSTR(RELAY_VIRTUAL_OUTPUT_UID);
                return scalar(result, uid && CFEqual(uid, expected) ? (box ? Box : Device) : kAudioObjectUnknown);
            }
        }
    } else if (object == Box) {
        switch (key) {
            case kAudioBoxPropertyBoxUID: return string(result, CFSTR(RELAY_VIRTUAL_OUTPUT_UID ".box"));
            case kAudioBoxPropertyTransportType: return scalar(result, kAudioDeviceTransportTypeVirtual);
            case kAudioBoxPropertyAcquired:
            case kAudioBoxPropertyHasAudio: return scalar(result, 1);
            case kAudioBoxPropertyHasMIDI:
            case kAudioBoxPropertyHasVideo:
            case kAudioBoxPropertyIsProtected:
            case kAudioBoxPropertyAcquisitionFailed: return scalar(result, 0);
            case kAudioBoxPropertyDeviceList: return scalar(result, Device);
        }
    } else if (object == Device) {
        switch (key) {
            case kAudioDevicePropertyDeviceUID: return string(result, CFSTR(RELAY_VIRTUAL_OUTPUT_UID));
            case kAudioDevicePropertyModelUID: return string(result, CFSTR(RELAY_VIRTUAL_OUTPUT_UID ".model"));
            case kAudioDevicePropertyTransportType: return scalar(result, kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices: return scalar(result, Device);
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyIsHidden: return scalar(result, 0);
            case kAudioDevicePropertyDeviceIsAlive: return scalar(result, 1);
            case kAudioDevicePropertyDeviceIsRunning: return scalar(result, running != 0);
            case kAudioDevicePropertyClockAlgorithm: return scalar(result, kAudioDeviceClockAlgorithmRaw);
            case kAudioDevicePropertyZeroTimeStampPeriod: return scalar(result, ClockPeriod);
            case kAudioDevicePropertyNominalSampleRate:
                return sendBytes(result, &format.mSampleRate, sizeof(Float64));
            case kAudioDevicePropertyAvailableNominalSampleRates: return sendBytes(result, &rate, sizeof(rate));
            case kAudioObjectPropertyCustomPropertyInfoList: {
                const AudioServerPlugInCustomPropertyInfo info = {
                    RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
                    kAudioServerPlugInCustomPropertyDataTypeNone
                };
                return sendBytes(result, &info, sizeof(info));
            }
            case RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY: {
                if (length) return kAudioHardwareBadPropertySizeError;
                if (result.destination) {
                    if (result.capacity < sizeof(CFDataRef)) return kAudioHardwareBadPropertySizeError;
                    OSStatus status = copyPCM(pid, result.destination);
                    if (status != noErr) return status;
                }
                *result.size = sizeof(CFDataRef);
                return noErr;
            }
        }
    } else if (object == Stream) {
        switch (key) {
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyStartingChannel: return scalar(result, 1);
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyLatency: return scalar(result, 0);
            case kAudioStreamPropertyTerminalType: return scalar(result, kAudioStreamTerminalTypeHeadphones);
            case kAudioStreamPropertyPhysicalFormat:
            case kAudioStreamPropertyVirtualFormat: return sendBytes(result, &format, sizeof(format));
            case kAudioStreamPropertyAvailablePhysicalFormats:
            case kAudioStreamPropertyAvailableVirtualFormats: {
                const AudioStreamRangedDescription description = { format, rate };
                return sendBytes(result, &description, sizeof(description));
            }
        }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus sizeOf(Driver d, AudioObjectID object, pid_t pid, const Address *a,
                       UInt32 length, const void *qualifier, UInt32 *size) {
    return property(d, object, pid, a, length, qualifier, (Result){0, size, NULL});
}

static Boolean has(Driver d, AudioObjectID object, pid_t pid, const Address *a) {
    UInt32 size;
    return sizeOf(d, object, pid, a, 0, NULL, &size) == noErr;
}

static OSStatus settable(Driver d, AudioObjectID object, pid_t pid, const Address *a, Boolean *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    *out = false;
    UInt32 size;
    return sizeOf(d, object, pid, a, 0, NULL, &size);
}

static OSStatus get(Driver d, AudioObjectID object, pid_t pid, const Address *a,
                    UInt32 length, const void *qualifier, UInt32 capacity, UInt32 *size, void *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    return property(d, object, pid, a, length, qualifier, (Result){capacity, size, out});
}

static OSStatus set(Driver d, AudioObjectID object, pid_t pid, const Address *a,
                    UInt32 length, const void *qualifier, UInt32 size, const void *value) {
    (void)length; (void)qualifier; (void)size; (void)value;
    Boolean writable;
    OSStatus status = settable(d, object, pid, a, &writable);
    return status == noErr ? kAudioHardwareUnsupportedOperationError : status;
}

static OSStatus initialize(Driver d, AudioServerPlugInHostRef host) {
    if (d != driver || !host) return kAudioHardwareBadObjectError;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.numer || !timebase.denom)
        return kAudioHardwareUnspecifiedError;
    ticksPerPeriod = 1e9 * timebase.denom / timebase.numer * ClockPeriod / format.mSampleRate;
    return noErr;
}

static OSStatus createDevice(Driver d, CFDictionaryRef description,
                             const AudioServerPlugInClientInfo *client, AudioObjectID *out) {
    (void)description; (void)client; (void)out;
    return d == driver ? kAudioHardwareUnsupportedOperationError : kAudioHardwareBadObjectError;
}

static OSStatus destroyDevice(Driver d, AudioObjectID object) {
    return d == driver && object == Device ? kAudioHardwareUnsupportedOperationError : kAudioHardwareBadObjectError;
}

static OSStatus clientChange(Driver d, AudioObjectID object, const AudioServerPlugInClientInfo *client) {
    if (d != driver || object != Device) return kAudioHardwareBadObjectError;
    return client ? noErr : kAudioHardwareIllegalOperationError;
}

static OSStatus configuration(Driver d, AudioObjectID object, UInt64 action, void *info) {
    (void)action; (void)info;
    return d == driver && object == Device ? kAudioHardwareUnsupportedOperationError : kAudioHardwareBadObjectError;
}

static ULONG retainDriver(void *d) {
    return d == driver ? ++references : 0;
}

static ULONG releaseDriver(void *d) {
    if (d != driver) return 0;
    UInt32 count = references;
    while (count && !atomic_compare_exchange_weak(&references, &count, count - 1)) {}
    return count ? count - 1 : 0;
}

static HRESULT query(void *d, REFIID uuid, LPVOID *out) {
    if (d != driver || !out) return E_NOINTERFACE;
    *out = NULL;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, uuid);
    if (!requested) return E_NOINTERFACE;
    bool matches = CFEqual(requested, IUnknownUUID) ||
        CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);
    if (!matches) return E_NOINTERFACE;
    retainDriver(d);
    *out = driver;
    return S_OK;
}

static AudioServerPlugInDriverInterface methods = {
    .QueryInterface = query, .AddRef = retainDriver, .Release = releaseDriver,
    .Initialize = initialize, .CreateDevice = createDevice, .DestroyDevice = destroyDevice,
    .AddDeviceClient = clientChange, .RemoveDeviceClient = clientChange,
    .PerformDeviceConfigurationChange = configuration, .AbortDeviceConfigurationChange = configuration,
    .HasProperty = has, .IsPropertySettable = settable, .GetPropertyDataSize = sizeOf,
    .GetPropertyData = get, .SetPropertyData = set,
    .StartIO = start, .StopIO = stop, .GetZeroTimeStamp = timestamp, .WillDoIOOperation = willDo,
    .BeginIOOperation = boundary, .DoIOOperation = process, .EndIOOperation = boundary
};

__attribute__((visibility("default")))
void *RelayVirtualOutput_Create(CFAllocatorRef allocator, CFUUIDRef type) {
    (void)allocator;
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retainDriver(driver);
    return driver;
}
