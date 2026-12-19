// Load the actual signed bundle into this process. All client HAL calls in
// the probe are bound to the three functions below, never to the Mac route.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CFPlugIn.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

static __typeof__(AudioObjectGetPropertyData) testGet;
static __typeof__(AudioObjectGetPropertyDataSize) testSize;
static __typeof__(AudioObjectSetPropertyData) testSet;
#define AudioObjectGetPropertyData testGet
#define AudioObjectGetPropertyDataSize testSize
#define AudioObjectSetPropertyData testSet
#define main probeMain
#include "../Probe/main.c"
#undef main

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #condition); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

enum { Output = 3, Stream = 4, Speakers = 20, USB = 21 };
static AudioServerPlugInDriverRef driver;
static AudioDeviceID selected, pending;
static unsigned writes, delay, reads;
static pid_t reader;
static bool absent, change, interrupt, noData, broken;
static const AudioServerPlugInHostInterface host = {0};

static void loadBundle(const char *path) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), true);
    CHECK(url);
    CFPlugInRef plugin = CFPlugInCreate(NULL, url);
    CFRelease(url);
    CHECK(plugin);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugin);
    CHECK(factories && CFArrayGetCount(factories) == 1);
    driver = CFPlugInInstanceCreate(NULL, CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID);
    CFRelease(factories);
    CHECK(driver && *driver);
    CHECK((*driver)->Initialize(driver, &host) == noErr);
    // Retain the CFPlugIn while its static interface is in use.
}

static OSStatus testSize(AudioObjectID id, const AudioObjectPropertyAddress *a, UInt32 n,
                         const void *q, UInt32 *bytes) {
    if (id == kAudioObjectSystemObject && a->mSelector == kAudioHardwarePropertyDevices) {
        *bytes = (absent ? 2 : 3) * sizeof(AudioDeviceID);
        return noErr;
    }
    return (*driver)->GetPropertyDataSize(driver, id, reader, a, n, q, bytes);
}

static OSStatus testGet(AudioObjectID id, const AudioObjectPropertyAddress *a, UInt32 n,
                        const void *q, UInt32 *bytes, void *out) {
    if (id == kAudioObjectSystemObject) {
        if (a->mSelector == kAudioHardwarePropertyDevices) {
            AudioDeviceID ids[] = {Output, USB, Speakers};
            CHECK(*bytes == sizeof(ids) - (absent ? sizeof(ids[0]) : 0));
            memcpy(out, ids, *bytes);
        } else {
            CHECK(a->mSelector == kAudioHardwarePropertyDefaultOutputDevice);
            CHECK(*bytes == sizeof(selected));
            if (pending && --delay == 0) { selected = pending; pending = 0; }
            memcpy(out, &selected, *bytes);
        }
        return noErr;
    }
    if (id == Speakers || id == USB) {
        CHECK(a->mSelector == kAudioDevicePropertyDeviceUID && *bytes == sizeof(CFStringRef));
        CFStringRef uid = id == Speakers ? CFSTR("speakers") : CFSTR("external");
        CFRetain(uid);
        memcpy(out, &uid, *bytes);
        return noErr;
    }
    if (a->mSelector == RELAY_VIRTUAL_OUTPUT_PCM_PROPERTY && selected == Output) {
        ++reads;
        if (interrupt) stop_handler(SIGINT);
        if (broken) {
            CFDataRef truncated = CFDataCreate(NULL, NULL, 0);
            memcpy(out, &truncated, sizeof(truncated));
            return noErr;
        }
        if (!noData) {
            const AudioServerPlugInIOCycleInfo cycle = {0};
            Float32 samples[] = {0.5f, -0.5f, 0.25f, -0.25f};
            CHECK((*driver)->DoIOOperation(driver, Output, Stream, 1,
                kAudioServerPlugInIOOperationWriteMix, 2, &cycle, samples, NULL) == noErr);
        }
        if (change) selected = USB;
    }
    return (*driver)->GetPropertyData(driver, id, reader, a, n, q, *bytes, bytes, out);
}

static OSStatus testSet(AudioObjectID id, const AudioObjectPropertyAddress *a, UInt32 n,
                        const void *q, UInt32 bytes, const void *value) {
    CHECK(id == kAudioObjectSystemObject && n == 0 && !q);
    CHECK(a->mSelector == kAudioHardwarePropertyDefaultOutputDevice && bytes == sizeof(pending));
    memcpy(&pending, value, bytes);
    CHECK(pending == Output || pending == Speakers);
    ++writes;
    delay = 2; // HAL accepts a write before the new device becomes observable.
    return noErr;
}

static int route(void) {
    selected = Speakers;
    writes = reads = 0;
    stop_signal = 0;
    char *args[] = {"probe-test", "--route", "1", NULL};
    return probeMain(3, args);
}

static void exercise(pid_t signedProbe) {
    reader = getpid(); // A different executable must fail before a route write.
    CHECK(route() == 1 && writes == 0 && reads == 0);
    reader = signedProbe;
    CHECK((*driver)->StartIO(driver, Output, 1) == noErr);
    CHECK(route() == 0 && writes == 2 && selected == Speakers && reads > 0);
    interrupt = true;
    CHECK(route() == 128 + SIGINT && writes == 2 && selected == Speakers);
    interrupt = false;
    broken = true;
    CHECK(route() == 1 && writes == 2 && selected == Speakers);
    broken = false;
    noData = true;
    CHECK(route() == 1 && writes == 2 && selected == Speakers);
    noData = false;
    change = true;
    CHECK(route() == 0 && writes == 1 && selected == USB);
    change = false;
    selected = Output;
    absent = true;
    writes = 0;
    CHECK(!restore_output(CFSTR("speakers")) && writes == 0);
    CHECK((*driver)->StopIO(driver, Output, 1) == noErr);
}

static pid_t child;
static void finishChild(void) {
    if (child > 0) {
        kill(child, SIGKILL);
        (void)waitpid(child, NULL, 0);
    }
}

int main(int argc, char **argv) {
    CHECK(argc == 3);
    loadBundle(argv[1]);
    // Supply the real signed executable's PID in place of the HAL host. The
    // child is suspended before main and cannot touch the actual audio route.
    posix_spawnattr_t attr;
    CHECK(posix_spawnattr_init(&attr) == 0);
    CHECK(posix_spawnattr_setflags(&attr, POSIX_SPAWN_START_SUSPENDED) == 0);
    char *args[] = {argv[2], "--help", NULL};
    extern char **environ;
    CHECK(posix_spawn(&child, argv[2], NULL, &attr, args, environ) == 0);
    posix_spawnattr_destroy(&attr);
    CHECK(atexit(finishChild) == 0);
    exercise(child);
    (*driver)->Release(driver);
    puts("PASS packaged factory, signed reader and 7 simulated routing cases. No system output changes.");
    return 0;
}
