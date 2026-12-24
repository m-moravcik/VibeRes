// Shows the demo harnesses only the example displays from
// scripts/virtual-display.m, the first as the built-in display and main, so a
// take on a Mac with other screens (or none built in) renders the laptop and
// monitor the website shows. Loaded into the harness process alone, with
// DYLD_INSERT_LIBRARIES; the app's code and every other process see the
// displays as they are. The Debug build has no hardened runtime, so dyld
// honours the variable.
//
//   clang -dynamiclib -framework CoreGraphics scripts/demo-displays.c \
//       -o build/demo-displays.dylib
//   VIBERES_DEMO_DISPLAYS="<built-in id> <external id>" \
//       DYLD_INSERT_LIBRARIES=build/demo-displays.dylib VibeRes.app/Contents/MacOS/VibeRes
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>

static CGDirectDisplayID shown[2];
static int count = -1;

static void load(void) {
    if (count >= 0) return;
    count = 0;
    const char *value = getenv("VIBERES_DEMO_DISPLAYS");
    unsigned int a = 0, b = 0;
    if (value && sscanf(value, "%u %u", &a, &b) == 2) {
        shown[0] = a;
        shown[1] = b;
        count = 2;
    }
}

static int isShown(CGDirectDisplayID id) {
    for (int i = 0; i < count; i++) if (shown[i] == id) return 1;
    return 0;
}

static CGError demo_CGGetActiveDisplayList(uint32_t max, CGDirectDisplayID *list, uint32_t *found) {
    load();
    if (count == 0) return CGGetActiveDisplayList(max, list, found);
    CGDirectDisplayID all[16];
    uint32_t n = 0;
    CGError error = CGGetActiveDisplayList(16, all, &n);
    if (error != kCGErrorSuccess) return error;
    // The built-in first, as the main display comes first.
    uint32_t out = 0;
    for (int i = 0; i < count; i++) {
        for (uint32_t j = 0; j < n; j++) {
            if (all[j] != shown[i]) continue;
            if (list && out < max) list[out] = all[j];
            out++;
        }
    }
    if (found) *found = list ? (out < max ? out : max) : out;
    return kCGErrorSuccess;
}

static boolean_t demo_CGDisplayIsBuiltin(CGDirectDisplayID id) {
    load();
    if (count == 0) return CGDisplayIsBuiltin(id);
    return id == shown[0];
}

static CGDirectDisplayID demo_CGMainDisplayID(void) {
    load();
    return count == 0 ? CGMainDisplayID() : shown[0];
}

static boolean_t demo_CGDisplayIsMain(CGDirectDisplayID id) {
    load();
    return count == 0 ? CGDisplayIsMain(id) : id == shown[0];
}

// The built-in at the origin, as the main display is; the external keeps
// its place beside it.
static CGRect demo_CGDisplayBounds(CGDirectDisplayID id) {
    load();
    CGRect bounds = CGDisplayBounds(id);
    if (count == 0 || !isShown(id)) return bounds;
    CGRect main = CGDisplayBounds(shown[0]);
    bounds.origin.x -= main.origin.x;
    bounds.origin.y -= main.origin.y;
    return bounds;
}

#define INTERPOSE(replacement, original) \
    __attribute__((used)) static struct { const void *r; const void *o; } \
    interpose_##original __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&replacement, (const void *)(unsigned long)&original }

INTERPOSE(demo_CGGetActiveDisplayList, CGGetActiveDisplayList);
INTERPOSE(demo_CGDisplayIsBuiltin, CGDisplayIsBuiltin);
INTERPOSE(demo_CGMainDisplayID, CGMainDisplayID);
INTERPOSE(demo_CGDisplayIsMain, CGDisplayIsMain);
INTERPOSE(demo_CGDisplayBounds, CGDisplayBounds);
