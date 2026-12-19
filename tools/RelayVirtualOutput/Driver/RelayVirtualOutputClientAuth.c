#include "RelayVirtualOutputBridge.h"
#include "RelayProbeRequirement.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <libproc.h>
#include <string.h>

// Called only by the non-realtime HAL property handler. Fail closed if the
// audio-server sandbox cannot resolve or validate the caller. There is no PID
// allowlist, bundle-name-only check, or fallback to unrestricted PCM access.
bool RelayVirtualOutputAuthorizeClient(pid_t pid) {
    if (pid <= 0) return false;
    struct proc_bsdinfo process;
    memset(&process, 0, sizeof(process));
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &process, sizeof(process)) != sizeof(process)) return false;
    uid_t consoleUID = (uid_t)-1;
    gid_t consoleGID = (gid_t)-1;
    CFStringRef consoleUser = SCDynamicStoreCopyConsoleUser(NULL, &consoleUID, &consoleGID);
    if (consoleUser) CFRelease(consoleUser);
    if (consoleUID == (uid_t)-1 || consoleUID == 0 || process.pbi_uid != consoleUID) return false;
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid);
    if (!number) return false;
    const void *keys[] = { kSecGuestAttributePid };
    const void *values[] = { number };
    CFDictionaryRef attributes = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(number);
    if (!attributes) return false;
    SecCodeRef code = NULL;
    OSStatus status = SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &code);
    CFRelease(attributes);
    if (status != errSecSuccess || !code) return false;
    SecRequirementRef requirement = NULL;
    status = SecRequirementCreateWithString(CFSTR(RELAY_PROBE_REQUIREMENT),
        kSecCSDefaultFlags, &requirement);
    bool allowed = status == errSecSuccess && requirement &&
        SecCodeCheckValidity(code, kSecCSStrictValidate, requirement) == errSecSuccess;
    if (requirement) CFRelease(requirement);
    CFRelease(code);
    return allowed;
}
