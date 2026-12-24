// Example displays for the demo harnesses: a stand-in for a 14-inch
// MacBook Pro's built-in Retina display and a 27-inch 4K monitor, so the
// website's clips and screenshots show a laptop with an external display on a
// Mac that has neither. They exist while this process runs and go away with
// it; nothing is written to the system's display settings, and the Mac's own
// displays keep their arrangement (the new ones are added beside them).
//
//   clang -fobjc-arc -framework Foundation -framework CoreGraphics \
//       scripts/virtual-display.m -o build/virtual-display
//   build/virtual-display &        # prints "<built-in id> <external id>"
//
// The harness process then sees only these two, the first as the built-in
// display and main: see scripts/demo-displays.c. The sizes are the ones
// macOS offers on those displays; the names are what the app shows.
//
// CGVirtualDisplay is CoreGraphics API without a public header, so the
// classes are declared here.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain) dispatch_queue_t queue;
@property (copy) NSString *name;
@property unsigned int maxPixelsWide;
@property unsigned int maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property unsigned int productID;
@property unsigned int vendorID;
@property unsigned int serialNum;
@property (copy) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain) NSArray *modes;
@property unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly) CGDirectDisplayID displayID;
@end

typedef struct {
    const char *name;
    unsigned int pixelsWide, pixelsHigh;
    CGSize millimeters;
    unsigned int vendor, product;
    double hz;
    // Scaled ("looks like") sizes in points, each drawn at 2x.
    unsigned int sizes[12][2];
    // The size the display starts at.
    unsigned int current[2];
} Preset;

static CGVirtualDisplay *make(const Preset *p) {
    CGVirtualDisplayDescriptor *descriptor = [CGVirtualDisplayDescriptor new];
    descriptor.queue = dispatch_get_main_queue();
    descriptor.name = [NSString stringWithUTF8String:p->name];
    descriptor.maxPixelsWide = p->pixelsWide;
    descriptor.maxPixelsHigh = p->pixelsHigh;
    descriptor.sizeInMillimeters = p->millimeters;
    descriptor.vendorID = p->vendor;
    descriptor.productID = p->product;
    descriptor.serialNum = 1;
    descriptor.terminationHandler = ^(id a, id b) { exit(0); };
    CGVirtualDisplay *display = [[CGVirtualDisplay alloc] initWithDescriptor:descriptor];
    if (!display) {
        fprintf(stderr, "virtual-display: could not create %s\n", p->name);
        exit(1);
    }
    NSMutableArray *modes = [NSMutableArray array];
    for (int i = 0; i < 12 && p->sizes[i][0]; i++) {
        [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:p->sizes[i][0] height:p->sizes[i][1] refreshRate:p->hz]];
    }
    CGVirtualDisplaySettings *settings = [CGVirtualDisplaySettings new];
    settings.hiDPI = 1;
    settings.modes = modes;
    if (![display applySettings:settings]) {
        fprintf(stderr, "virtual-display: could not give %s its sizes\n", p->name);
        exit(1);
    }
    return display;
}

// The size the display starts at, for this process only: it goes back with
// the display when the process ends.
static void start(CGDirectDisplayID display, const unsigned int size[2]) {
    NSDictionary *options = @{ (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES };
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)options));
    for (id mode in modes) {
        CGDisplayModeRef m = (__bridge CGDisplayModeRef)mode;
        if (CGDisplayModeGetWidth(m) == size[0] && CGDisplayModeGetHeight(m) == size[1] && CGDisplayModeGetPixelWidth(m) == 2 * size[0]) {
            CGDisplayConfigRef config;
            if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return;
            CGConfigureDisplayWithDisplayMode(config, display, m, NULL);
            CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
            return;
        }
    }
    fprintf(stderr, "virtual-display: no %ux%u size on display %u; it has:", size[0], size[1], display);
    for (id mode in modes) {
        CGDisplayModeRef m = (__bridge CGDisplayModeRef)mode;
        fprintf(stderr, " %zux%zu/%zu@%.0f", CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m), CGDisplayModeGetPixelWidth(m), CGDisplayModeGetRefreshRate(m));
    }
    fprintf(stderr, "\n");
    exit(1);
}

int main(void) {
    @autoreleasepool {
        static const Preset builtIn = {
            // A 14-inch MacBook Pro: a 3024 x 1964 panel, its largest
            // scaled size drawn at 3600 x 2338.
            "Built-in Retina Display", 3600, 2338, {302, 196}, 0x0610, 0xA14E, 120,
            {{1800, 1169}, {1800, 1125}, {1512, 982}, {1512, 945}, {1352, 878}, {1352, 845},
             {1280, 800}, {1147, 745}, {1024, 665}, {1024, 640}},
            {1512, 982},
        };
        static const Preset external = {
            // A 27-inch 3840 x 2160 monitor, its largest scaled size drawn
            // at 6016 x 3384.
            "27-inch 4K Display", 6016, 3384, {597, 336}, 0xEEEE, 0x4B27, 60,
            {{3008, 1692}, {2560, 1440}, {2304, 1296}, {1920, 1080}, {1600, 900}, {1280, 720}},
            {2560, 1440},
        };
        CGVirtualDisplay *a = make(&builtIn);
        CGVirtualDisplay *b = make(&external);
        // Let the window server bring both online before their sizes are set.
        [NSThread sleepForTimeInterval:2];
        start(a.displayID, builtIn.current);
        start(b.displayID, external.current);
        printf("%u %u\n", a.displayID, b.displayID);
        fflush(stdout);
        // Ends with the process: SIGTERM or SIGINT.
        dispatch_main();
    }
}
