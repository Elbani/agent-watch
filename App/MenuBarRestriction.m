#import "MenuBarRestriction.h"
#import <dlfcn.h>
#import <objc/runtime.h>

static void (^sHandler)(BOOL);
static id sSession;

// The state is a one-byte Swift value, passed by address. Zero means unrestricted.
static __attribute__((swiftcall)) void changed(const uint8_t *state, __attribute__((swift_context)) void *context) {
    BOOL restricted = *state != 0;
    dispatch_async(dispatch_get_main_queue(), ^{ sHandler(restricted); });
}

void MenuBarRestrictionObserve(void (^handler)(BOOL)) {
    void *lib = dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_NOW);
    Class cls = objc_getClass("MenuBarClientCore.VisibilityRestrictionMonitorSession");
    if (!lib || !cls) return;
    __attribute__((swiftcall)) void (*set)(const void *, void *, __attribute__((swift_context)) void *) =
        dlsym(lib, "$s17MenuBarClientCore35VisibilityRestrictionMonitorSessionC03setE28RestrictionsDidChangeHandleryyyAA012MBVisibilityF5StateOcSgF");
    __attribute__((swiftcall)) void (*activate)(__attribute__((swift_context)) void *) =
        dlsym(lib, "$s17MenuBarClientCore35VisibilityRestrictionMonitorSessionC8activateyyF");
    if (!set || !activate) return;
    sHandler = [handler copy];
    sSession = [[cls alloc] init];
    set((const void *)changed, NULL, (__bridge void *)sSession);
    activate((__bridge void *)sSession);
}
