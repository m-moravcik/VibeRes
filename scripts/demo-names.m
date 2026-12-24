// Display names for the demo harnesses. On a Mac whose own built-in display
// is also called "Built-in Retina Display", AppKit tells the two apart by
// appending " (2)" to the example display's NSScreen.localizedName. Loaded
// into the harness process only (scripts/demo-takes.sh), this drops that
// suffix so every take shows the example displays by the names they were
// given, whatever Mac records it.
//
//   clang -fobjc-arc -dynamiclib -framework AppKit \
//       scripts/demo-names.m -o build/demo-names.dylib
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static IMP original;

static NSString *demoLocalizedName(id self, SEL _cmd) {
    NSString *name = ((NSString *(*)(id, SEL))original)(self, _cmd);
    NSRegularExpression *suffix =
        [NSRegularExpression regularExpressionWithPattern:@" \\(\\d+\\)$" options:0 error:nil];
    return [suffix stringByReplacingMatchesInString:name options:0
                                              range:NSMakeRange(0, name.length) withTemplate:@""];
}

__attribute__((constructor)) static void install(void) {
    Method method = class_getInstanceMethod([NSScreen class], @selector(localizedName));
    original = method_setImplementation(method, (IMP)demoLocalizedName);
}
