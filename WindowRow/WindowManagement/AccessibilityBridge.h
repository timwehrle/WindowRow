#include <ApplicationServices/ApplicationServices.h>

// AX has no public window ID attribute. Weak-link the lookup so setup can
// explain an unsupported OS instead of matching windows by ambiguous titles.
extern AXError _AXUIElementGetWindow(AXUIElementRef _Nonnull, CGWindowID * _Nonnull) __attribute__((weak_import));
static inline bool windowIDsAvailable(void) { return _AXUIElementGetWindow != NULL; }

// Swift imports this constant as mutable global state.
static inline CFStringRef _Nonnull accessibilityPromptKey(void) CF_RETURNS_NOT_RETAINED { return kAXTrustedCheckOptionPrompt; }
