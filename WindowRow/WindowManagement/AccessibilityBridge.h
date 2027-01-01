#include <ApplicationServices/ApplicationServices.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>

// AX has no public window ID attribute. Weak-link the lookup so setup can
// explain an unsupported OS instead of matching windows by ambiguous titles.
extern AXError _AXUIElementGetWindow(AXUIElementRef _Nonnull, CGWindowID * _Nonnull) __attribute__((weak_import));
static inline bool windowIDsAvailable(void) { return _AXUIElementGetWindow != NULL; }

// macOS has no public API to read the active Space ID per display. Weak-link
// the SkyLight lookup so each Space keeps its own strip, falling back cleanly
// to one strip per display if unavailable.
typedef int CGSConnectionID;
extern CGSConnectionID CGSMainConnectionID(void) __attribute__((weak_import));
extern CFArrayRef _Nullable CGSCopyManagedDisplaySpaces(CGSConnectionID cid) __attribute__((weak_import));
extern CFArrayRef _Nullable CGSCopySpacesForWindows(CGSConnectionID cid, int mask, CFArrayRef _Nonnull windowIDs) __attribute__((weak_import));

// Resolve these independently so a missing symbol only disables its own check.
static inline uint64_t currentManagedSpace(CFStringRef _Nonnull display) {
    static uint64_t (*current)(CGSConnectionID, CFStringRef);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        current = dlsym(RTLD_DEFAULT, "SLSManagedDisplayGetCurrentSpace");
    });
    return CGSMainConnectionID && current ? current(CGSMainConnectionID(), display) : 0;
}

static inline bool managedDisplayIsAnimating(CFStringRef _Nonnull display) {
    static bool (*animating)(CGSConnectionID, CFStringRef);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        animating = dlsym(RTLD_DEFAULT, "SLSManagedDisplayIsAnimating");
    });
    return CGSMainConnectionID && animating && animating(CGSMainConnectionID(), display);
}

// Copy wrappers forward a +1 Copy result. Explicit ownership lets Swift
// import them as CFArray instead of Unmanaged<CFArray>.
static inline CFArrayRef _Nullable copyManagedDisplaySpaces(void) CF_RETURNS_RETAINED {
    if (CGSMainConnectionID == NULL || CGSCopyManagedDisplaySpaces == NULL) {
        return NULL;
    }
    return CGSCopyManagedDisplaySpaces(CGSMainConnectionID());
}

static inline CFArrayRef _Nullable copyWindowIDs(CGWindowID windowID) CF_RETURNS_RETAINED {
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &windowID);
    if (number == NULL) {
        return NULL;
    }
    const void *values[1] = { number };
    CFArrayRef windowIDs = CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks);
    CFRelease(number);
    return windowIDs;
}

static inline CFArrayRef _Nullable copySpacesForWindow(CGWindowID windowID) CF_RETURNS_RETAINED {
    if (CGSMainConnectionID == NULL || CGSCopySpacesForWindows == NULL) {
        return NULL;
    }
    CFArrayRef windowIDs = copyWindowIDs(windowID);
    if (windowIDs == NULL) {
        return NULL;
    }
    // 0x7 = all spaces (current, other, and fullscreen)
    CFArrayRef spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 0x7, windowIDs);
    CFRelease(windowIDs);
    return spaces;
}

// These SkyLight functions are absent from the public SDK. Resolve them
// once at runtime so older systems can use the standard window radius.
static inline double windowCornerRadius(CGWindowID windowID) {
    static CFTypeRef (*queryWindows)(CGSConnectionID, CFArrayRef, uint32_t);
    static CFTypeRef (*copyIterator)(CFTypeRef);
    static bool (*advance)(CFTypeRef);
    static CFArrayRef (*getRadii)(CFTypeRef);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queryWindows = dlsym(RTLD_DEFAULT, "SLSWindowQueryWindows");
        copyIterator = dlsym(RTLD_DEFAULT, "SLSWindowQueryResultCopyWindows");
        advance = dlsym(RTLD_DEFAULT, "SLSWindowIteratorAdvance");
        getRadii = dlsym(RTLD_DEFAULT, "SLSWindowIteratorGetCornerRadii");
    });
    if (!CGSMainConnectionID || !queryWindows || !copyIterator || !advance || !getRadii) {
        return -1;
    }
    CFArrayRef ids = copyWindowIDs(windowID);
    if (!ids) return -1;
    CFTypeRef query = queryWindows(CGSMainConnectionID(), ids, 0);
    CFRelease(ids);
    if (!query) return -1;
    CFTypeRef iterator = copyIterator(query);
    CFRelease(query);
    if (!iterator) return -1;

    double radius = -1;
    // Despite its Get name, SkyLight returns an owned array.
    CFArrayRef radii = advance(iterator) ? getRadii(iterator) : NULL;
    if (radii) {
        if (CFArrayGetCount(radii) > 0) {
            CFNumberRef first = CFArrayGetValueAtIndex(radii, 0);
            if (CFGetTypeID(first) == CFNumberGetTypeID()) {
                CFNumberGetValue(first, kCFNumberDoubleType, &radius);
            }
        }
        CFRelease(radii);
    }
    CFRelease(iterator);
    return radius;
}

// WindowServer emits these when a window joins or leaves a Space, including
// the WindowManager backdrop. The callback has process lifetime and no context.
typedef void (*SpaceWindowCallback)(uint32_t, const void * _Nullable, size_t, void * _Nullable);
static inline void observeSpaceWindows(SpaceWindowCallback _Nonnull callback) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGError (*subscribe)(SpaceWindowCallback, uint32_t, void *) =
            dlsym(RTLD_DEFAULT, "SLSRegisterNotifyProc");
        if (!subscribe) return;
        subscribe(callback, 1325, NULL);
        subscribe(callback, 1326, NULL);
    });
}

// Request Exposé fading as a visual hint. The panel still needs explicit hiding.
static inline void setWindowExposeFade(CGWindowID windowID) {
    static CGError (*setTags)(CGSConnectionID, CGWindowID, uint64_t *, int);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        setTags = dlsym(RTLD_DEFAULT, "SLSSetWindowTags");
        if (!setTags) {
            setTags = dlsym(RTLD_DEFAULT, "CGSSetWindowTags");
        }
    });
    if (!CGSMainConnectionID || !setTags || windowID == 0) {
        return;
    }
    // Bit 9 = kCGSExposeFadeTagBit.
    uint64_t tags = (1ULL << 9);
    setTags(CGSMainConnectionID(), windowID, &tags, 64);
}

// Swift imports this constant as mutable global state.
static inline CFStringRef _Nonnull accessibilityPromptKey(void) CF_RETURNS_NOT_RETAINED { return kAXTrustedCheckOptionPrompt; }

// Experimental cross-app focus. SkyLight's private event record layout can
// change independently of symbol availability. Always verify via AX afterward.
static inline bool focusSingleWindow(pid_t pid, CGWindowID windowID) {
    static CGError (*activate)(ProcessSerialNumber *, uint32_t, uint32_t);
    static CGError (*post)(ProcessSerialNumber *, uint8_t *);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        activate = dlsym(RTLD_DEFAULT, "_SLPSSetFrontProcessWithOptions");
        post = dlsym(RTLD_DEFAULT, "SLPSPostEventRecordTo");
    });
    if (!activate || !post || !windowID) return false;

    ProcessSerialNumber process = {0};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus status = GetProcessForPID(pid, &process);
#pragma clang diagnostic pop
    const uint32_t userGenerated = 0x200;
    if (status != noErr || activate(&process, windowID, userGenerated) != kCGErrorSuccess) return false;

    // Key-window event pair. Use off-screen coordinates so these records
    // don't target content in the receiving window.
    uint8_t record[248] = {0};
    record[4] = sizeof record;
    record[58] = 0x10;
    memcpy(record + 60, &windowID, sizeof windowID);
    const double coordinate = -1000000.0;
    for (size_t offset = 16; offset < 48; offset += sizeof coordinate) {
        memcpy(record + offset, &coordinate, sizeof coordinate);
    }
    record[8] = 1;
    CGError down = post(&process, record);
    record[8] = 2;
    CGError up = post(&process, record);
    return down == kCGErrorSuccess && up == kCGErrorSuccess;
}
