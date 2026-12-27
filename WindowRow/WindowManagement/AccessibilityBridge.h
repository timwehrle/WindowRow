#include <ApplicationServices/ApplicationServices.h>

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

// Both wrappers forward a +1 Copy result. Explicit ownership lets Swift
// import them as CFArray instead of Unmanaged<CFArray>.
static inline CFArrayRef _Nullable copyManagedDisplaySpaces(void) CF_RETURNS_RETAINED {
    if (CGSMainConnectionID == NULL || CGSCopyManagedDisplaySpaces == NULL) {
        return NULL;
    }
    return CGSCopyManagedDisplaySpaces(CGSMainConnectionID());
}

static inline CFArrayRef _Nullable copySpacesForWindow(CGWindowID windowID) CF_RETURNS_RETAINED {
    if (CGSMainConnectionID == NULL || CGSCopySpacesForWindows == NULL) {
        return NULL;
    }
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &windowID);
    if (number == NULL) {
        return NULL;
    }
    const void *values[1] = { number };
    CFArrayRef windowIDs = CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks);
    CFRelease(number);
    if (windowIDs == NULL) {
        return NULL;
    }
    // 0x7 = all spaces (current, other, and fullscreen)
    CFArrayRef spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 0x7, windowIDs);
    CFRelease(windowIDs);
    return spaces;
}

// Swift imports this constant as mutable global state.
static inline CFStringRef _Nonnull accessibilityPromptKey(void) CF_RETURNS_NOT_RETAINED { return kAXTrustedCheckOptionPrompt; }
