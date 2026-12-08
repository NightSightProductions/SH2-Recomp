// The splash screen. Unreal's own decodes its picture with WIC on a thread of its own, which the runtime does not
// have (the game runs with -nosplash, src/game.c): the game's Splash.bmp is shown here instead, in a borderless
// window in the middle of the screen, from the start of the renderer until the first picture is on its way to the screen.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#include <stdatomic.h>
#include "rn.h"

char *rt_host_path(const char *win);
static NSWindow *splash; static _Atomic int state;      // 0 not shown yet, 1 shown, 2 gone
// The game's own window opens a moment after (black, over the whole screen when full screen): while the splash is up
// it is kept invisible, so the splash stands alone on the desktop as on Windows. Looked at on every turn of the main
// run loop, which is where the runtime makes and shows windows.
static CFRunLoopObserverRef watch;
// (the game's windows only: a panel is the system's or the runtime's own message, and one that cannot be seen
// leaves the game waiting behind the splash for an answer nobody can give)
static void others(CGFloat alpha) {
    for (NSWindow *w in NSApp.windows) if (w != splash && ![w isKindOfClass:NSPanel.class] && w.alphaValue != alpha) w.alphaValue = alpha;
}

void rn_splash_show(void) {
    int z = 0; if (!atomic_compare_exchange_strong(&state, &z, 1)) return;
    const char *e = getenv("RT_RN_SPLASH"); if (e && !atoi(e)) { state = 2; return; }
    char *p = rt_host_path("..\\..\\Content\\Splash\\Splash.bmp");
    if (!p) { RN_LOG("splash: no Splash.bmp\n"); state = 2; return; }
    NSString *path = [NSString stringWithUTF8String:p]; free(p);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (state != 1) return;
        NSImage *img = [[NSImage alloc] initWithContentsOfFile:path];
        NSBitmapImageRep *rep = (NSBitmapImageRep *)img.representations.firstObject;
        if (!img || !rep) { RN_LOG("splash: %s cannot be read\n", path.UTF8String); return; }
        NSScreen *scr = NSScreen.mainScreen; CGFloat w = rep.pixelsWide, h = rep.pixelsHigh;
        NSRect f = NSMakeRect(NSMidX(scr.frame) - w / 2, NSMidY(scr.frame) - h / 2, w, h);
        NSWindow *win = [[NSWindow alloc] initWithContentRect:f styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        win.releasedWhenClosed = NO; win.level = NSFloatingWindowLevel; win.ignoresMouseEvents = YES; win.hasShadow = YES;
        NSImageView *v = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        v.image = img; v.imageScaling = NSImageScaleAxesIndependently; win.contentView = v;
        [win orderFrontRegardless];
        splash = win;
        others(0);
        watch = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeSources | kCFRunLoopBeforeWaiting | kCFRunLoopAfterWaiting, true, 0,
            ^(CFRunLoopObserverRef o, CFRunLoopActivity a) { if (splash) others(0); });
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, kCFRunLoopCommonModes);
        RN_LOG("splash: %s shown (%dx%d)\n", path.lastPathComponent.UTF8String, (int)w, (int)h);
    });
}
// The window opens and presents black frames at once, long before there is a picture (the sound device alone takes
// seconds): the splash stays until the first picture is uploaded for the screen (the opening films' first frame).
static _Atomic int ready;
void rn_splash_ready(void) { ready = 1; }
void rn_splash_hide(int late) {
    if (!ready && !late) return;
    if (atomic_exchange(&state, 2) != 1) return;
    dispatch_async(dispatch_get_main_queue(), ^{ if (splash) { if (watch) { CFRunLoopObserverInvalidate(watch); CFRelease(watch); watch = NULL; } [splash orderOut:nil]; [splash close]; splash = nil; others(1); RN_LOG("splash: gone\n"); } });
}
