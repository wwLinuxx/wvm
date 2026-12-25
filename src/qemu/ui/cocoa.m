/*
 * QEMU Cocoa CG display driver
 *
 * Copyright (c) 2008 Mike Kronenberg
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#include "qemu/osdep.h"

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#include <crt_externs.h>

#include "qemu/help-texts.h"
#include "qemu-main.h"
#include "standard-headers/linux/input-event-codes.h"
#include "ui/clipboard.h"
#include "ui/console.h"
#include "ui/input.h"
#include "ui/kbd-state.h"
#include "ui/vim-host-bridge.h"
#include "system/system.h"
#include "system/runstate.h"
#include "system/runstate-action.h"
#include "system/cpu-throttle.h"
#include "qapi/error.h"
#include "qapi/qapi-commands-block.h"
#include "qapi/qapi-commands-machine.h"
#include "qapi/qapi-commands-misc.h"
#include "system/blockdev.h"
#include "qemu-version.h"
#include "qemu/cutils.h"
#include "qemu/main-loop.h"
#include "qemu/module.h"
#include "qemu/error-report.h"
#include <Carbon/Carbon.h>
#include <sys/un.h>
#include "hw/core/cpu.h"

#ifndef MAC_OS_VERSION_14_0
#define MAC_OS_VERSION_14_0 140000
#endif

//#define DEBUG

#ifdef DEBUG
#define COCOA_DEBUG(...)  { (void) fprintf (stdout, __VA_ARGS__); }
#else
#define COCOA_DEBUG(...)  ((void) 0)
#endif

#define cgrect(nsrect) (*(CGRect *)&(nsrect))

#define UC_CTRL_KEY "\xe2\x8c\x83"
#define UC_ALT_KEY "\xe2\x8c\xa5"

typedef struct {
    int width;
    int height;
} QEMUScreen;

@class QemuCocoaPasteboardTypeOwner;

static void cocoa_update(DisplayChangeListener *dcl,
                         int x, int y, int w, int h);

static void cocoa_switch(DisplayChangeListener *dcl,
                         DisplaySurface *surface);

static void cocoa_refresh(DisplayChangeListener *dcl);
static bool cocoa_metal_active; /* BQL protected */
static void cocoa_metal_scanout(DisplayChangeListener *dcl, void *texture,
                                void (*done)(void *), void *opaque);
static void cocoa_mouse_set(DisplayChangeListener *dcl, int x, int y, bool on);
static void cocoa_cursor_define(DisplayChangeListener *dcl, QEMUCursor *cursor);

static const DisplayChangeListenerOps dcl_ops = {
    .dpy_name          = "cocoa",
    .dpy_metal_scanout = cocoa_metal_scanout,
    .dpy_gfx_update = cocoa_update,
    .dpy_gfx_switch = cocoa_switch,
    .dpy_refresh = cocoa_refresh,
    .dpy_mouse_set = cocoa_mouse_set,
    .dpy_cursor_define = cocoa_cursor_define,
};
static DisplayChangeListener dcl;
static QKbdState *kbd;
static int cursor_hide = 1;
static int left_command_key_enabled = 1;
static bool swap_opt_cmd;

static bool always_smooth; /* -display cocoa,zoom-interpolation=on */
static NSMenuItem *fullScreenItem;
static NSTextField *pauseLabel;

static bool allow_events;

static bool frame_announced;    /* showFrame is on its way to the main thread */
static uint64_t frame_sequence; /* the last frame of the graphics card that went to the window; 0: none */
static uint64_t refresh_period = GUI_REFRESH_INTERVAL_DEFAULT; /* ms, of the Mac's screen */

static NSInteger cbchangecount = -1;
static QemuClipboardInfo *cbinfo;
static QemuEvent cbevent;
static QemuCocoaPasteboardTypeOwner *cbowner;

// Utility functions to run specified code block with the BQL held
typedef void (^CodeBlock)(void);
typedef bool (^BoolCodeBlock)(void);

static void with_bql(CodeBlock block)
{
    bool locked = bql_locked();
    if (!locked) {
        bql_lock();
    }
    block();
    if (!locked) {
        bql_unlock();
    }
}

static bool bool_with_bql(BoolCodeBlock block)
{
    bool locked = bql_locked();
    bool val;

    if (!locked) {
        bql_lock();
    }
    val = block();
    if (!locked) {
        bql_unlock();
    }
    return val;
}

static int cocoa_keycode_to_linux(int keycode)
{
    if (qemu_input_map_osx_to_linux_len <= keycode) {
        error_report("(cocoa) warning unknown keycode 0x%x", keycode);
        return 0;
    }
    return qemu_input_map_osx_to_linux[keycode];
}

/* Displays an alert dialog box with the specified message */
static void QEMU_Alert(NSString *message)
{
    NSAlert *alert;
    alert = [NSAlert new];
    [alert setMessageText: message];
    [alert runModal];
}

/* Handles any errors that happen with a device transaction */
static void handleAnyDeviceErrors(Error * err)
{
    if (err) {
        QEMU_Alert([NSString stringWithCString: error_get_pretty(err)
                                      encoding: NSASCIIStringEncoding]);
        error_free(err);
    }
}

/*
 ------------------------------------------------------
    QemuCocoaView
 ------------------------------------------------------
*/
@interface QemuCocoaView : NSView
{
    QEMUScreen screen;
    pixman_image_t *pixman_image;
    /* The state surrounding mouse grabbing is potentially confusing.
     * isAbsoluteEnabled tracks qemu_input_is_absolute() [ie "is the emulated
     *   pointing device an absolute-position one?"], but is only updated on
     *   next refresh.
     * isMouseGrabbed tracks whether GUI events are directed to the guest;
     *   it controls whether special keys like Cmd get sent to the guest,
     *   and whether we capture the mouse when in non-absolute mode.
     */
    BOOL isMouseGrabbed;
    BOOL isAbsoluteEnabled;
    CFMachPortRef eventsTap;
    int ownResize; /* above zero while resizeWindow changes the window */
    CGColorSpaceRef colorspace;
    CALayer *cursorLayer;
    CAMetalLayer *metalLayer;
    id<MTLCommandQueue> metalQueue;
    BOOL showsFrames;       /* the metal layer shows frames of the graphics card */
    int framesWaiting;      /* given to macOS, not on the screen yet */
    CFTimeInterval lastFrame;
    QEMUCursor *cursor;
    int mouseX;
    int mouseY;
    bool mouseOn;
}
- (void) switchSurface:(pixman_image_t *)image;
- (void) presentMetal:(id<MTLTexture>)texture done:(void (*)(void *))done
               opaque:(void *)opaque;
- (void) showFrame;
- (void) updateVisibility;
- (void) place;
- (BOOL) holdsPointer;
- (void) grabMouse;
- (void) ungrabMouse;
- (void) setFullGrab:(id)sender;
- (void) handleMonitorInput:(NSEvent *)event;
- (bool) handleEvent:(NSEvent *)event;
- (bool) handleEventLocked:(NSEvent *)event;
- (void) notifyMouseModeChange;
- (BOOL) isMouseGrabbed;
- (QEMUScreen) gscreen;
- (void) raiseAllKeys;
@end

QemuCocoaView *cocoaView;

/* All of the window, black. The picture of Windows lies in its middle and keeps its proportions, in full screen as well. */
@interface WVMRoomView : NSView
@end

@implementation WVMRoomView
- (BOOL) isOpaque
{
    return YES;
}

- (void) drawRect:(NSRect)rect
{
    [[NSColor blackColor] setFill];
    NSRectFill(rect);
}

- (void) resizeSubviewsWithOldSize:(NSSize)old
{
    [cocoaView place];
}
@end

static CGEventRef handleTapEvent(CGEventTapProxy proxy, CGEventType type, CGEventRef cgEvent, void *userInfo)
{
    QemuCocoaView *view = userInfo;
    NSEvent *event = [NSEvent eventWithCGEvent:cgEvent];
    if ([view isMouseGrabbed] && [view handleEvent:event]) {
        COCOA_DEBUG("Global events tap: qemu handled the event, capturing!\n");
        return NULL;
    }
    COCOA_DEBUG("Global events tap: qemu did not handle the event, letting it through...\n");

    return cgEvent;
}

@implementation QemuCocoaView
- (id)initWithFrame:(NSRect)frameRect
{
    COCOA_DEBUG("QemuCocoaView: initWithFrame\n");

    self = [super initWithFrame:frameRect];
    if (self) {

        NSTrackingAreaOptions options = NSTrackingActiveInKeyWindow |
                                        NSTrackingMouseEnteredAndExited |
                                        NSTrackingMouseMoved |
                                        NSTrackingInVisibleRect;

        NSTrackingArea *trackingArea =
            [[NSTrackingArea alloc] initWithRect:CGRectZero
                                         options:options
                                           owner:self
                                        userInfo:nil];

        [self addTrackingArea:trackingArea];
        [trackingArea release];
        screen.width = frameRect.size.width;
        screen.height = frameRect.size.height;
        colorspace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
#if MAC_OS_X_VERSION_MAX_ALLOWED >= MAC_OS_VERSION_14_0
        [self setClipsToBounds:YES];
#endif
        [self setWantsLayer:YES];
        cursorLayer = [[CALayer alloc] init];
        [cursorLayer setAnchorPoint:CGPointMake(0, 1)];
        [cursorLayer setAutoresizingMask:kCALayerMaxXMargin |
                                         kCALayerMinYMargin];
        [[self layer] addSublayer:cursorLayer];

    }
    return self;
}

- (void) dealloc
{
    COCOA_DEBUG("QemuCocoaView: dealloc\n");

    if (pixman_image) {
        pixman_image_unref(pixman_image);
    }

    if (eventsTap) {
        CFRelease(eventsTap);
    }

    CGColorSpaceRelease(colorspace);
    [cursorLayer release];
    [metalQueue release];
    [metalLayer release];
    cursor_unref(cursor);
    [super dealloc];
}

- (BOOL) isOpaque
{
    return YES;
}

- (void) viewDidMoveToWindow
{
    [self resizeWindow];
}

- (void) selectConsoleLocked:(unsigned int)index
{
    QemuConsole *con = qemu_console_lookup_by_index(index);
    if (!con) {
        return;
    }

    if (!kbd) {
        return;
    }
    qemu_console_unregister_listener(&dcl);
    qkbd_state_switch_console(kbd, con);
    qemu_console_register_listener(con, &dcl, &dcl_ops);
    [self notifyMouseModeChange];
    [self updateUIInfo];
}

- (void) hideCursor
{
    if (!cursor_hide) {
        return;
    }
    [NSCursor hide];
}

- (void) unhideCursor
{
    if (!cursor_hide) {
        return;
    }
    [NSCursor unhide];
}

- (void)setMouseX:(int)x y:(int)y on:(bool)on
{
    CGPoint position;

    mouseX = x;
    mouseY = y;
    mouseOn = on;

    position.x = mouseX;
    position.y = screen.height - mouseY;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [cursorLayer setPosition:position];
    [cursorLayer setHidden:!mouseOn];
    [CATransaction commit];
}

- (void)setCursor:(QEMUCursor *)given_cursor
{
    CGDataProviderRef provider;
    CGImageRef image;
    CGRect bounds = CGRectZero;

    cursor_unref(cursor);
    cursor = given_cursor;

    if (!cursor) {
        return;
    }

    cursor_ref(cursor);

    bounds.size.width = cursor->width;
    bounds.size.height = cursor->height;

    provider = CGDataProviderCreateWithData(
        NULL,
        cursor->data,
        cursor->width * cursor->height * 4,
        NULL
    );

    image = CGImageCreate(
        cursor->width, //width
        cursor->height, //height
        8, //bitsPerComponent
        32, //bitsPerPixel
        cursor->width * 4, //bytesPerRow
        colorspace, //colorspace
        kCGBitmapByteOrder32Little | kCGImageAlphaFirst, //bitmapInfo
        provider, //provider
        NULL, //decode
        0, //interpolate
        kCGRenderingIntentDefault //intent
    );

    CGDataProviderRelease(provider);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [cursorLayer setBounds:bounds];
    [cursorLayer setContents:(id)image];
    [CATransaction commit];
    CGImageRelease(image);
}

- (void) drawRect:(NSRect) rect
{
    COCOA_DEBUG("QemuCocoaView: drawRect\n");

    // get CoreGraphic context
    CGContextRef viewContextRef = [[NSGraphicsContext currentContext] CGContext];

    bool smooth = [self needsSmoothing];
    CGContextSetInterpolationQuality(viewContextRef, smooth ? kCGInterpolationLow : kCGInterpolationNone);
    CGContextSetShouldAntialias (viewContextRef, NO);

    // draw screen bitmap directly to Core Graphics context
    if (!pixman_image) {
        // Draw request before any guest device has set up a framebuffer:
        // just draw an opaque black rectangle
        CGContextSetRGBFillColor(viewContextRef, 0, 0, 0, 1.0);
        CGContextFillRect(viewContextRef, NSRectToCGRect(rect));
    } else {
        int w = pixman_image_get_width(pixman_image);
        int h = pixman_image_get_height(pixman_image);
        int bitsPerPixel = PIXMAN_FORMAT_BPP(pixman_image_get_format(pixman_image));
        int stride = pixman_image_get_stride(pixman_image);
        CGDataProviderRef dataProviderRef = CGDataProviderCreateWithData(
            NULL,
            pixman_image_get_data(pixman_image),
            stride * h,
            NULL
        );
        CGImageRef imageRef = CGImageCreate(
            w, //width
            h, //height
            DIV_ROUND_UP(bitsPerPixel, 8) * 2, //bitsPerComponent
            bitsPerPixel, //bitsPerPixel
            stride, //bytesPerRow
            colorspace, //colorspace
            kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, //bitmapInfo
            dataProviderRef, //provider
            NULL, //decode
            0, //interpolate
            kCGRenderingIntentDefault //intent
        );
        // selective drawing code (draws only dirty rectangles) (OS X >= 10.4)
        const NSRect *rectList;
        NSInteger rectCount;
        int i;
        CGImageRef clipImageRef;
        CGRect clipRect;

        [self getRectsBeingDrawn:&rectList count:&rectCount];
        for (i = 0; i < rectCount; i++) {
            /* Smoothing mixes neighbours: draw some more than was asked for, macOS cuts it off. Else the edges of the parts show. */
            NSRect part = smooth ? NSIntersectionRect(NSInsetRect(NSIntegralRect(rectList[i]), -2, -2), NSMakeRect(0, 0, w, h)) : rectList[i];
            clipRect = part;
            clipRect.origin.y = (float)h - (clipRect.origin.y + clipRect.size.height);
            clipImageRef = CGImageCreateWithImageInRect(
                                                        imageRef,
                                                        clipRect
                                                        );
            CGContextDrawImage (viewContextRef, cgrect(part), clipImageRef);
            CGImageRelease (clipImageRef);
        }
        CGImageRelease (imageRef);
        CGDataProviderRelease(dataProviderRef);
    }
}

- (NSSize)fixAspectRatio:(NSSize)max
{
    NSSize scaled;
    NSSize fixed;

    scaled.width = screen.width * max.height;
    scaled.height = screen.height * max.width;

    /*
     * Here screen is our guest's output size, and max is the size of the
     * largest possible area of the screen we can display on.
     * We want to scale up (screen.width x screen.height) by either:
     *   1) max.height / screen.height
     *   2) max.width / screen.width
     * With the first scale factor the scale will result in an output height of
     * max.height (i.e. we will fill the whole height of the available screen
     * space and have black bars left and right) and with the second scale
     * factor the scaling will result in an output width of max.width (i.e. we
     * fill the whole width of the available screen space and have black bars
     * top and bottom). We need to pick whichever keeps the whole of the guest
     * output on the screen, which is to say the smaller of the two scale
     * factors.
     * To avoid doing more division than strictly necessary, instead of directly
     * comparing scale factors 1 and 2 we instead calculate and compare those
     * two scale factors multiplied by (screen.height * screen.width).
     */
    if (scaled.width < scaled.height) {
        fixed.width = scaled.width / screen.height;
        fixed.height = max.height;
    } else {
        fixed.width = max.width;
        fixed.height = scaled.height / screen.width;
    }

    return fixed;
}

/* The helper of VMware Tools (src/vmtools) hears about the window in datagrams. It may be missing, slow or gone: nothing waits for it. */
/* The name is UTF-8, which %s would not read as such. */
static NSString *vm_name(void)
{
    const char *name = qemu_get_vm_name();
    return name ? [NSString stringWithUTF8String:name] : nil;
}

static NSString *window_title(void)
{
    NSString *name = vm_name();
    return name ? [@"WVM - " stringByAppendingString:name] : @"WVM";
}

static void tools_event(const char *text)
{
    static int fd = -2;
    static struct sockaddr_un to = { .sun_family = AF_UNIX };
    if (fd == -2) {
        const char *path = getenv("WVM_TOOLS_EVENTS");
        fd = -1;
        if (path && strlen(path) < sizeof(to.sun_path)) {
            pstrcpy(to.sun_path, sizeof(to.sun_path), path);
            fd = socket(AF_UNIX, SOCK_DGRAM, 0);
            if (fd >= 0) {
                fcntl(fd, F_SETFD, FD_CLOEXEC);
            }
        }
    }
    if (fd >= 0) {
        sendto(fd, text, strlen(text), MSG_DONTWAIT, (struct sockaddr *)&to, sizeof(to));
    }
}

/* SCREEN=auto in settings.conf: Windows takes the size of the window, pixel for pixel. */
static bool fit_window(void)
{
    static int fit = -1;
    if (fit < 0) {
        const char *value = getenv("WVM_FIT");
        fit = value && !strcmp(value, "1");
    }
    return fit;
}

/* "Zoom To Fit" in the View menu: off shows one pixel of Windows as one of the screen, and less only if there is no room for that. */
static bool zoom_to_fit = true;

/* What the window offers to the picture. In full screen the camera of a MacBook is not part of it. */
- (NSRect) room
{
    NSView *all = [self superview];
    return all ? [all safeAreaRect] : [self frame];
}

/* In whole steps (1, 2 ...) each pixel of Windows is a square of pixels of the screen, and nothing gets blurred. In between, for example
 * 1920 on 3600, copying pixels would make one column in eight half as wide as the others, and letters uneven. */
- (BOOL) needsSmoothing
{
    CGFloat steps = [self frame].size.width * [[self window] backingScaleFactor] / screen.width;
    return always_smooth || fabs(steps - round(steps)) > 0.0005;
}

- (void) place
{
    NSRect room = [self room];
    CGFloat pixels = [[self window] backingScaleFactor] ?: 1;
    NSSize size = [self fixAspectRatio:room.size];
    NSSize own = NSMakeSize(screen.width / pixels, screen.height / pixels);

    if (own.width <= room.size.width && own.height <= room.size.height &&
        (!zoom_to_fit || (fit_window() && size.width - own.width < 16 && size.height - own.height < 16))) {
        size = own;
    } else if (fabs(size.width - room.size.width) < 1 && fabs(size.height - room.size.height) < 1) {
        size = room.size; /* a window has whole points, the proportions of Windows seldom do */
    }
    NSRect frame = NSMakeRect(room.origin.x + (room.size.width - size.width) / 2, room.origin.y + (room.size.height - size.height) / 2,
                              size.width, size.height);
    frame.origin.x = round(frame.origin.x * pixels) / pixels;
    frame.origin.y = round(frame.origin.y * pixels) / pixels;
    [self setFrame:frame];
    [self updateBounds];
    [self setNeedsDisplay:YES];
}

- (void) sendWindowSize
{
    NSSize size = [self room].size;
    CGFloat pixels = [[self window] backingScaleFactor];
    char text[48];
    if (fit_window()) {
        snprintf(text, sizeof(text), "size %ld %ld", lround(size.width * pixels), lround(size.height * pixels));
        tools_event(text);
    }
}

/* The user or macOS changed the window. When Windows changes its resolution the window follows it, and that must not send a wish back. */
- (void) windowSizeChanged
{
    if (!fit_window() || ownResize || [[self window] inLiveResize]) {
        return;
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(sendWindowSize) object:nil];
    [self performSelector:@selector(sendWindowSize) withObject:nil afterDelay:0.3];
}

- (void) resizeWindow
{
    ownResize++;
    if (!([[self window] styleMask] & NSWindowStyleMaskFullScreen)) { /* a full screen window belongs to macOS, only the picture in it moves */
        if (fit_window()) {
            [[self window] setContentResizeIncrements:NSMakeSize(1, 1)]; /* and with that no fixed aspect ratio */
        } else {
            [[self window] setContentAspectRatio:NSMakeSize(screen.width, screen.height)];
        }
        static BOOL sized;
        NSSize want = [self room].size;
        if (!sized && screen.width >= 1600) {
            NSSize room = [[[self window] screen] visibleFrame].size;
            want = NSMakeSize(room.width * 0.92, (room.height - 40) * 0.92);
        }
        want = [self fixAspectRatio:want];
        CGFloat pixels = [[self window] backingScaleFactor];
        NSSize exact = NSMakeSize(screen.width / pixels, screen.height / pixels);
        /* One pixel of Windows on one of the screen, unless Windows chose another size on its own. */
        if (fit_window() && fabs(exact.width - want.width) < 16 && fabs(exact.height - want.height) < 16) {
            want = exact;
        } else if (!zoom_to_fit) {
            NSSize most = [self fixAspectRatio:[[[self window] screen] visibleFrame].size];
            want = exact.width < most.width ? exact : most;
        }
        [[self window] setContentSize:want];
        if (!sized && screen.width >= 1600) {
            sized = YES;
            [[self window] center];
            [self sendWindowSize];
        }
    }
    [self place];
    ownResize--;
}

- (void) updateBounds
{
    [self setBoundsSize:NSMakeSize(screen.width, screen.height)];
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

- (void) updateUIInfoLocked
{
    /* Must be called with the BQL, i.e. via updateUIInfo */
    NSSize frameSize;
    QemuUIInfo info = { 0 };

    if (!qemu_console_is_graphic(dcl.con)) {
        return;
    }

    if ([self window]) {
        NSDictionary *description = [[[self window] screen] deviceDescription];
        CGDirectDisplayID display = [[description objectForKey:@"NSScreenNumber"] unsignedIntValue];
        NSSize screenSize = [[[self window] screen] frame].size;
        CGSize screenPhysicalSize = CGDisplayScreenSize(display);
        CVDisplayLinkRef displayLink;

        frameSize = [self room].size;

        if (!CVDisplayLinkCreateWithCGDisplay(display, &displayLink)) {
            CVTime period = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(displayLink);
            CVDisplayLinkRelease(displayLink);
            if (!(period.flags & kCVTimeIsIndefinite)) {
                refresh_period = 1000 * period.timeValue / period.timeScale;
                if (qemu_metal_zc_is_visible()) {
                    qemu_console_listener_set_refresh(&dcl, refresh_period);
                }
                info.refresh_rate = (int64_t)1000 * period.timeScale / period.timeValue;
            }
        }

        info.width_mm = frameSize.width / screenSize.width * screenPhysicalSize.width;
        info.height_mm = frameSize.height / screenSize.height * screenPhysicalSize.height;
    } else {
        frameSize = [self frame].size;
        info.width_mm = 0;
        info.height_mm = 0;
    }

    info.xoff = 0;
    info.yoff = 0;
    info.width = frameSize.width * [[self window] backingScaleFactor];
    info.height = frameSize.height * [[self window] backingScaleFactor];
    if (getenv("PVG_TRACE_UI")) {
        fprintf(stderr,"PVG UI points=%.0fx%.0f scale=%.1f pixels=%ux%u\n",
                frameSize.width,frameSize.height,[[self window] backingScaleFactor],
                info.width,info.height);
    }

    if (getenv("VM_FOLLOW_WINDOW")) {
        qemu_console_set_ui_info(dcl.con, &info, TRUE);
    }
}

#pragma clang diagnostic pop

- (void) updateUIInfo
{
    if (!allow_events) {
        /*
         * Don't try to tell QEMU about UI information in the application
         * startup phase -- we haven't yet registered dcl with the QEMU UI
         * layer.
         * When cocoa_display_init() does register the dcl, the UI layer
         * will call cocoa_switch(), which will call updateUIInfo, so
         * we don't lose any information here.
         */
        return;
    }

    with_bql(^{
        [self updateUIInfoLocked];
    });
}

- (void) switchSurface:(pixman_image_t *)image
{
    COCOA_DEBUG("QemuCocoaView: switchSurface\n");
    [metalLayer setHidden:YES];
    showsFrames = NO;
    qatomic_set(&frame_sequence, 0);

    int w = pixman_image_get_width(image);
    int h = pixman_image_get_height(image);

    if (w != screen.width || h != screen.height) {
        // Resize before we trigger the redraw, or we'll redraw at the wrong size
        COCOA_DEBUG("switchSurface: new size %d x %d\n", w, h);
        screen.width = w;
        screen.height = h;
        char text[48];
        snprintf(text, sizeof(text), "screen %d %d", w, h);
        tools_event(text);
        [self resizeWindow];
    }

    // update screenBuffer
    if (pixman_image) {
        pixman_image_unref(pixman_image);
    }

    pixman_image = image;
    [self showFrame];
}

- (void) presentMetal:(id<MTLTexture>)texture done:(void (*)(void *))done
               opaque:(void *)opaque
{
    if (!metalLayer) {
        metalLayer = [[CAMetalLayer alloc] init];
        metalLayer.device = texture.device;
        metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        metalLayer.framebufferOnly = NO;
        metalLayer.colorspace = colorspace; /* as in drawRect */
        metalLayer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
        metalQueue = [texture.device newCommandQueue];
        [[self layer] insertSublayer:metalLayer below:cursorLayer];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    metalLayer.frame = [self bounds];
    metalLayer.drawableSize = CGSizeMake(texture.width, texture.height);
    metalLayer.magnificationFilter = [self needsSmoothing] ? kCAFilterLinear : kCAFilterNearest;
    metalLayer.hidden = NO;
    [CATransaction commit];
    id<CAMetalDrawable> drawable = [metalLayer nextDrawable];
    if (!drawable || !metalQueue) {
        qatomic_set(&frame_sequence, 0); /* cocoa_refresh tries again */
        done(opaque);
        return;
    }
    id<MTLCommandBuffer> command = [metalQueue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(texture.width, texture.height, 1)
                toTexture:drawable.texture destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    [command presentDrawable:drawable];
    [command addCompletedHandler:^(id<MTLCommandBuffer> cb) { done(opaque); }];
    framesWaiting++;
    lastFrame = CACurrentMediaTime();
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        dispatch_async(dispatch_get_main_queue(), ^{
            framesWaiting = MAX(framesWaiting - 1, 0);
            [self showFrame];
        });
    }];
    [command commit];
}

/*
 * The VMware graphics card leaves finished frames in memory that the GPU shares between processes (IOSurface). They go to the
 * window without a copy through the CPU: no readback, no drawRect and no wait for the timer behind cocoa_refresh. The card
 * leaves this path when Windows draws without 3D, for example while it starts; then drawRect shows the picture as before.
 */
- (void) showFrame
{
    void *texture;
    uint64_t sequence;

    if (!qemu_metal_zc_is_active()) {
        if (showsFrames) {
            showsFrames = NO;
            [metalLayer setHidden:YES];
            [self setNeedsDisplay:YES];
        }
        return;
    }
    if (!qemu_metal_zc_is_visible()) {
        return; /* a screenshot of a hidden window makes a frame, too */
    }
    /* Only the newest frame counts, and nextDrawable blocks the main thread when three are waiting. The end of a wait calls again;
     * the time limit is for a frame that macOS dropped without telling. */
    if (framesWaiting >= 2) {
        if (CACurrentMediaTime() - lastFrame < 0.1) {
            return;
        }
        framesWaiting = 0;
    }
    /* A frame of another size belongs to a resolution that switchSurface has not heard of yet, or not anymore. */
    if (!qemu_metal_zc_has_new_frame(frame_sequence) ||
        !qemu_metal_zc_acquire_mtl_texture(screen.width, screen.height, &texture, NULL, NULL, &sequence)) {
        return;
    }
    qatomic_set(&frame_sequence, sequence);
    showsFrames = YES;
    [self presentMetal:(id<MTLTexture>)texture done:qemu_metal_zc_release_mtl_texture opaque:texture];
}

/* A window that nobody sees (closed to the background, minimized, covered, on another space) gets no frames, and the card is asked for
 * news as rarely as without a window. When it comes back, the card sends the newest frame at once. */
- (void) updateVisibility
{
    bool visible = ([[self window] occlusionState] & NSWindowOcclusionStateVisible) != 0;

    if (visible == qemu_metal_zc_is_visible()) {
        return;
    }
    qemu_metal_zc_set_visible(visible);
    with_bql(^{
        if (dcl.ds) {
            qemu_console_listener_set_refresh(&dcl, visible ? refresh_period : GUI_REFRESH_INTERVAL_IDLE);
        }
    });
    qatomic_set(&frame_sequence, 0); /* send the picture again even if Windows has drawn nothing meanwhile */
    [self showFrame];
}

- (void) setFullGrab:(id)sender
{
    COCOA_DEBUG("QemuCocoaView: setFullGrab\n");

    CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp) | CGEventMaskBit(kCGEventFlagsChanged);
    eventsTap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                 mask, handleTapEvent, self);
    if (!eventsTap) {
        warn_report("Could not create event tap, system key combos will not be captured.\n");
        return;
    } else {
        COCOA_DEBUG("Global events tap created! Will capture system key combos.\n");
    }

    CFRunLoopRef runLoop = CFRunLoopGetCurrent();
    if (!runLoop) {
        warn_report("Could not obtain current CF RunLoop, system key combos will not be captured.\n");
        return;
    }

    CFRunLoopSourceRef tapEventsSrc = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventsTap, 0);
    if (!tapEventsSrc ) {
        warn_report("Could not obtain current CF RunLoop, system key combos will not be captured.\n");
        return;
    }

    CFRunLoopAddSource(runLoop, tapEventsSrc, kCFRunLoopDefaultMode);
    CFRelease(tapEventsSrc);
}

- (void) toggleKey: (unsigned int)keycode {
    qkbd_state_key_event(kbd, keycode, !qkbd_state_key_get(kbd, keycode));
}

// Does the work of sending input to the monitor
- (void) handleMonitorInput:(NSEvent *)event
{
    int keysym = 0;
    int control_key = 0;

    // if the control key is down
    if ([event modifierFlags] & NSEventModifierFlagControl) {
        control_key = 1;
    }

    /* translates Macintosh keycodes to QEMU's keysym */

    static const int without_control_translation[] = {
        [0 ... 0xff] = 0,   // invalid key

        [kVK_UpArrow]       = QEMU_KEY_UP,
        [kVK_DownArrow]     = QEMU_KEY_DOWN,
        [kVK_RightArrow]    = QEMU_KEY_RIGHT,
        [kVK_LeftArrow]     = QEMU_KEY_LEFT,
        [kVK_Home]          = QEMU_KEY_HOME,
        [kVK_End]           = QEMU_KEY_END,
        [kVK_PageUp]        = QEMU_KEY_PAGEUP,
        [kVK_PageDown]      = QEMU_KEY_PAGEDOWN,
        [kVK_ForwardDelete] = QEMU_KEY_DELETE,
        [kVK_Delete]        = QEMU_KEY_BACKSPACE,
    };

    static const int with_control_translation[] = {
        [0 ... 0xff] = 0,   // invalid key

        [kVK_UpArrow]       = QEMU_KEY_CTRL_UP,
        [kVK_DownArrow]     = QEMU_KEY_CTRL_DOWN,
        [kVK_RightArrow]    = QEMU_KEY_CTRL_RIGHT,
        [kVK_LeftArrow]     = QEMU_KEY_CTRL_LEFT,
        [kVK_Home]          = QEMU_KEY_CTRL_HOME,
        [kVK_End]           = QEMU_KEY_CTRL_END,
        [kVK_PageUp]        = QEMU_KEY_CTRL_PAGEUP,
        [kVK_PageDown]      = QEMU_KEY_CTRL_PAGEDOWN,
    };

    if (control_key != 0) { /* If the control key is being used */
        if ([event keyCode] < ARRAY_SIZE(with_control_translation)) {
            keysym = with_control_translation[[event keyCode]];
        }
    } else {
        if ([event keyCode] < ARRAY_SIZE(without_control_translation)) {
            keysym = without_control_translation[[event keyCode]];
        }
    }

    // if not a key that needs translating
    if (keysym == 0) {
        NSString *ks = [event characters];
        if ([ks length] > 0) {
            keysym = [ks characterAtIndex:0];
        }
    }

    if (keysym) {
        QemuTextConsole *con = QEMU_TEXT_CONSOLE(dcl.con);
        qemu_text_console_put_keysym(con, keysym);
    }
}

- (bool) handleEvent:(NSEvent *)event
{
    return bool_with_bql(^{
        return [self handleEventLocked:event];
    });
}

- (bool) handleEventLocked:(NSEvent *)event
{
    /* Return true if we handled the event, false if it should be given to OSX */
    COCOA_DEBUG("QemuCocoaView: handleEvent\n");
    if (!kbd) {
        return false; /* the display is already being torn down */
    }
    InputButton button;
    unsigned int keycode;
    NSUInteger modifiers = [event modifierFlags];

    /*
     * Check -[NSEvent modifierFlags] here.
     *
     * There is a NSEventType for an event notifying the change of
     * -[NSEvent modifierFlags], NSEventTypeFlagsChanged but these operations
     * are performed for any events because a modifier state may change while
     * the application is inactive (i.e. no events fire) and we don't want to
     * wait for another modifier state change to detect such a change.
     *
     * NSEventModifierFlagCapsLock requires a special treatment. The other flags
     * are handled in similar manners.
     *
     * NSEventModifierFlagCapsLock
     * ---------------------------
     *
     * If CapsLock state is changed, "up" and "down" events will be fired in
     * sequence, effectively updates CapsLock state on the guest.
     *
     * The other flags
     * ---------------
     *
     * If a flag is not set, fire "up" events for all keys which correspond to
     * the flag. Note that "down" events are not fired here because the flags
     * checked here do not tell what exact keys are down.
     *
     * If one of the keys corresponding to a flag is down, we rely on
     * -[NSEvent keyCode] of an event whose -[NSEvent type] is
     * NSEventTypeFlagsChanged to know the exact key which is down, which has
     * the following two downsides:
     * - It does not work when the application is inactive as described above.
     * - It malfactions *after* the modifier state is changed while the
     *   application is inactive. It is because -[NSEvent keyCode] does not tell
     *   if the key is up or down, and requires to infer the current state from
     *   the previous state. It is still possible to fix such a malfanction by
     *   completely leaving your hands from the keyboard, which hopefully makes
     *   this implementation usable enough.
     */
    if (!!(modifiers & NSEventModifierFlagCapsLock) !=
        qkbd_state_modifier_get(kbd, QKBD_MOD_CAPSLOCK)) {
        qkbd_state_key_event(kbd, KEY_CAPSLOCK, true);
        qkbd_state_key_event(kbd, KEY_CAPSLOCK, false);
    }

    if (!(modifiers & NSEventModifierFlagShift)) {
        qkbd_state_key_event(kbd, KEY_LEFTSHIFT, false);
        qkbd_state_key_event(kbd, KEY_RIGHTSHIFT, false);
    }
    if (!(modifiers & NSEventModifierFlagControl)) {
        qkbd_state_key_event(kbd, KEY_LEFTCTRL, false);
        qkbd_state_key_event(kbd, KEY_RIGHTCTRL, false);
    }
    if (!(modifiers & NSEventModifierFlagOption)) {
        if (swap_opt_cmd) {
            qkbd_state_key_event(kbd, KEY_LEFTMETA, false);
            qkbd_state_key_event(kbd, KEY_RIGHTMETA, false);
        } else {
            qkbd_state_key_event(kbd, KEY_LEFTALT, false);
            qkbd_state_key_event(kbd, KEY_RIGHTALT, false);
        }
    }
    if (!(modifiers & NSEventModifierFlagCommand)) {
        if (swap_opt_cmd) {
            qkbd_state_key_event(kbd, KEY_LEFTALT, false);
            qkbd_state_key_event(kbd, KEY_RIGHTALT, false);
        } else {
            qkbd_state_key_event(kbd, KEY_LEFTMETA, false);
            qkbd_state_key_event(kbd, KEY_RIGHTMETA, false);
        }
    }

    switch ([event type]) {
        case NSEventTypeFlagsChanged:
            switch ([event keyCode]) {
                case kVK_Shift:
                    if (!!(modifiers & NSEventModifierFlagShift)) {
                        [self toggleKey:KEY_LEFTSHIFT];
                    }
                    break;

                case kVK_RightShift:
                    if (!!(modifiers & NSEventModifierFlagShift)) {
                        [self toggleKey:KEY_RIGHTSHIFT];
                    }
                    break;

                case kVK_Control:
                    if (!!(modifiers & NSEventModifierFlagControl)) {
                        [self toggleKey:KEY_LEFTCTRL];
                    }
                    break;

                case kVK_RightControl:
                    if (!!(modifiers & NSEventModifierFlagControl)) {
                        [self toggleKey:KEY_RIGHTCTRL];
                    }
                    break;

                case kVK_Option:
                    if (!!(modifiers & NSEventModifierFlagOption)) {
                        if (swap_opt_cmd) {
                            [self toggleKey:KEY_LEFTMETA];
                        } else {
                            [self toggleKey:KEY_LEFTALT];
                        }
                    }
                    break;

                case kVK_RightOption:
                    if (!!(modifiers & NSEventModifierFlagOption)) {
                        if (swap_opt_cmd) {
                            [self toggleKey:KEY_RIGHTMETA];
                        } else {
                            [self toggleKey:KEY_RIGHTALT];
                        }
                    }
                    break;

                /* Don't pass command key changes to guest unless mouse is grabbed */
                case kVK_Command:
                    if (isMouseGrabbed &&
                        !!(modifiers & NSEventModifierFlagCommand) &&
                        left_command_key_enabled) {
                        if (swap_opt_cmd) {
                            [self toggleKey:KEY_LEFTALT];
                        } else {
                            [self toggleKey:KEY_LEFTMETA];
                        }
                    }
                    break;

                case kVK_RightCommand:
                    if (isMouseGrabbed &&
                        !!(modifiers & NSEventModifierFlagCommand)) {
                        if (swap_opt_cmd) {
                            [self toggleKey:KEY_RIGHTALT];
                        } else {
                            [self toggleKey:KEY_RIGHTMETA];
                        }
                    }
                    break;
            }
            return true;
        case NSEventTypeKeyDown:
            keycode = cocoa_keycode_to_linux([event keyCode]);

            /* Command-F belongs to the window, also while the pointer is over the picture. Windows has already got the Windows key and
             * would open its menu when that goes up alone, so it gets a key in between that does nothing. */
            if ([event keyCode] == kVK_ANSI_F && (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                NSEventModifierFlagControl | NSEventModifierFlagOption)) == NSEventModifierFlagCommand) {
                if (qkbd_state_key_get(kbd, KEY_LEFTMETA) || qkbd_state_key_get(kbd, KEY_RIGHTMETA) ||
                    qkbd_state_key_get(kbd, KEY_LEFTALT) || qkbd_state_key_get(kbd, KEY_RIGHTALT)) {
                    qkbd_state_key_event(kbd, KEY_LEFTCTRL, true);
                    qkbd_state_key_event(kbd, KEY_LEFTCTRL, false);
                }
                return false;
            }

            // forward command key combos to the host UI unless the mouse is grabbed
            if (!isMouseGrabbed && ([event modifierFlags] & NSEventModifierFlagCommand)) {
                return false;
            }

            // default

            // handle control + alt Key Combos (ctrl+alt+[1..9,g] is reserved for QEMU)
            if (([event modifierFlags] & NSEventModifierFlagControl) && ([event modifierFlags] & NSEventModifierFlagOption)) {
                NSString *keychar = [event charactersIgnoringModifiers];
                if ([keychar length] == 1) {
                    char key = [keychar characterAtIndex:0];
                    switch (key) {

                        // enable graphic console
                        case '1' ... '9':
                            [self selectConsoleLocked:key - '0' - 1]; /* ascii math */
                            return true;

                        // release the mouse grab
                        case 'g':
                            [self ungrabMouse];
                            return true;
                    }
                }
            }

            if (qemu_console_is_graphic(dcl.con)) {
                qkbd_state_key_event(kbd, keycode, true);
            } else {
                [self handleMonitorInput: event];
            }
            return true;
        case NSEventTypeKeyUp:
            keycode = cocoa_keycode_to_linux([event keyCode]);

            // don't pass the guest a spurious key-up if we treated this
            // command-key combo as a host UI action
            if (!isMouseGrabbed && ([event modifierFlags] & NSEventModifierFlagCommand)) {
                return true;
            }

            if (qemu_console_is_graphic(dcl.con)) {
                qkbd_state_key_event(kbd, keycode, false);
            }
            return true;
        case NSEventTypeScrollWheel:
            /*
             * Send wheel events to the guest regardless of window focus.
             * This is in-line with standard Mac OS X UI behaviour.
             */

            if ([event hasPreciseScrollingDeltas]) { // trackpad, Magic Mouse
                [self handlePreciseScroll:event];
                return true;
            }

            /* Determine if this is a scroll up or scroll down event */
            if ([event deltaY] != 0) {
                button = ([event deltaY] > 0) ?
                    INPUT_BUTTON_WHEEL_UP : INPUT_BUTTON_WHEEL_DOWN;
            } else if ([event deltaX] != 0) {
                button = ([event deltaX] > 0) ?
                    INPUT_BUTTON_WHEEL_LEFT : INPUT_BUTTON_WHEEL_RIGHT;
            } else {
                /*
                 * We shouldn't have got a scroll event when deltaY and delta Y
                 * are zero, hence no harm in dropping the event
                 */
                return true;
            }

            qemu_input_queue_btn(dcl.con, button, true);
            qemu_input_event_sync();
            qemu_input_queue_btn(dcl.con, button, false);
            qemu_input_event_sync();

            return true;
        default:
            return false;
    }
}

/*
 * A page in the guest moves as far as the fingers would move it on the Mac, with the same run-out: the Mac's own events, the ones after the
 * fingers have left included, go on in 1/120 of a wheel click. Windows browsers scroll 100 pixels for a click.
 */
- (void) handlePreciseScroll:(NSEvent *)event
{
    static CGFloat rest;
    static int axis; // of this gesture, as in the Mac's own views: 0 not known yet, 1 vertical, 2 horizontal
    static NSEventModifierFlags keys;
    NSEventModifierFlags now = [event modifierFlags] & (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift |
        NSEventModifierFlagCommand);
    CGFloat dx = [event scrollingDeltaX], dy = [event scrollingDeltaY];

    if ([event phase] & (NSEventPhaseMayBegin | NSEventPhaseBegan)) {
        axis = 0;
        rest = 0;
    } else if ([event phase] == NSEventPhaseNone && [event momentumPhase] == NSEventPhaseNone) {
        axis = 0; // a device without gestures
    }
    if ([event momentumPhase] == NSEventPhaseNone) {
        keys = now;
    } else if (keys != now) {
        return; // Control pressed while the page runs out must not zoom it
    }
    if (!axis && (dx != 0 || dy != 0)) {
        axis = fabs(dx) > fabs(dy) ? 2 : 1;
    }
    if (!axis || !([self frame].size.width > 0)) {
        return;
    }
    rest += (axis == 1 ? dy : -dx) * screen.width / [self frame].size.width * INPUT_SCROLL_CLICK / 100;
    int distance = (int)rest;
    rest -= distance;
    qemu_input_queue_scroll(dcl.con, axis == 1 ? INPUT_AXIS_Y : INPUT_AXIS_X, distance);
}

- (void) handleMouseEvent:(NSEvent *)event button:(InputButton)button down:(bool)down
{
    if (!isMouseGrabbed) {
        return;
    }

    with_bql(^{
        qemu_input_queue_btn(dcl.con, button, down);
    });

    [self handleMouseEvent:event];
}

- (void) handleMouseEvent:(NSEvent *)event
{
    if (!isMouseGrabbed) {
        return;
    }

    with_bql(^{
        if (isAbsoluteEnabled) {
            /* In pixels of Windows, see updateBounds. A drag may leave the picture; Windows then stays at its edge. */
            NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
            CGFloat x = MIN(MAX(p.x, 0), screen.width);
            CGFloat y = MIN(MAX(p.y, 0), screen.height);

            /* Note that the origin for Cocoa mouse coords is bottom left, not top left. */
            qemu_input_queue_abs(dcl.con, INPUT_AXIS_X, x, 0, screen.width);
            qemu_input_queue_abs(dcl.con, INPUT_AXIS_Y, screen.height - y, 0, screen.height);
        } else {
            qemu_input_queue_rel(dcl.con, INPUT_AXIS_X, [event deltaX]);
            qemu_input_queue_rel(dcl.con, INPUT_AXIS_Y, [event deltaY]);
        }

        qemu_input_event_sync();
    });
}

- (void) mouseExited:(NSEvent *)event
{
    if (isAbsoluteEnabled && isMouseGrabbed) {
        [self ungrabMouse];
    }
}

- (void) mouseEntered:(NSEvent *)event
{
    if (isAbsoluteEnabled && !isMouseGrabbed) {
        [self grabMouse];
    }
}

- (void) mouseMoved:(NSEvent *)event
{
    [self handleMouseEvent:event];
}

- (void) mouseDown:(NSEvent *)event
{
    [self handleMouseEvent:event button:INPUT_BUTTON_LEFT down:true];
}

- (void) rightMouseDown:(NSEvent *)event
{
    [self handleMouseEvent:event button:INPUT_BUTTON_RIGHT down:true];
}

- (void) otherMouseDown:(NSEvent *)event
{
    [self handleMouseEvent:event button:INPUT_BUTTON_MIDDLE down:true];
}

- (void) mouseDragged:(NSEvent *)event
{
    [self handleMouseEvent:event];
}

- (void) rightMouseDragged:(NSEvent *)event
{
    [self handleMouseEvent:event];
}

- (void) otherMouseDragged:(NSEvent *)event
{
    [self handleMouseEvent:event];
}

- (void) mouseUp:(NSEvent *)event
{
    if (!isMouseGrabbed) {
        [self grabMouse];
    }

    [self handleMouseEvent:event button:INPUT_BUTTON_LEFT down:false];
}

- (void) rightMouseUp:(NSEvent *)event
{
    [self handleMouseEvent:event button:INPUT_BUTTON_RIGHT down:false];
}

- (void) otherMouseUp:(NSEvent *)event
{
    [self handleMouseEvent:event button:INPUT_BUTTON_MIDDLE down:false];
}

- (BOOL) holdsPointer
{
    NSPoint p = [self convertPoint:[[self window] mouseLocationOutsideOfEventStream] fromView:nil];
    return !isAbsoluteEnabled || NSPointInRect(p, [self bounds]);
}

- (void) grabMouse
{
    COCOA_DEBUG("QemuCocoaView: grabMouse\n");

    [[self window] setTitle:[window_title() stringByAppendingString:@" (" UC_CTRL_KEY UC_ALT_KEY "G releases the mouse)"]];
    [self hideCursor];
    CGAssociateMouseAndMouseCursorPosition(isAbsoluteEnabled);
    isMouseGrabbed = TRUE; // while isMouseGrabbed = TRUE, QemuCocoaApp sends all events to [cocoaView handleEvent:]
}

- (void) ungrabMouse
{
    COCOA_DEBUG("QemuCocoaView: ungrabMouse\n");

    [[self window] setTitle:window_title()];
    [self unhideCursor];
    CGAssociateMouseAndMouseCursorPosition(TRUE);
    isMouseGrabbed = FALSE;
    [self raiseAllButtons];
}

- (void) notifyMouseModeChange {
    bool tIsAbsoluteEnabled = bool_with_bql(^{
        return qemu_input_is_absolute(dcl.con);
    });

    if (tIsAbsoluteEnabled == isAbsoluteEnabled) {
        return;
    }

    isAbsoluteEnabled = tIsAbsoluteEnabled;

    if (isMouseGrabbed) {
        if (isAbsoluteEnabled) {
            [self ungrabMouse];
        } else {
            CGAssociateMouseAndMouseCursorPosition(isAbsoluteEnabled);
        }
    }
}
- (BOOL) isMouseGrabbed {return isMouseGrabbed;}
- (QEMUScreen) gscreen {return screen;}

/*
 * Makes the target think all down keys are being released.
 * This prevents a stuck key problem, since we will not see
 * key up events for those keys after we have lost focus.
 */
- (void) raiseAllKeys
{
    with_bql(^{
        if (kbd) {
            qkbd_state_lift_all_keys(kbd);
        }
    });
}

- (void) raiseAllButtons
{
    with_bql(^{
        qemu_input_queue_btn(dcl.con, INPUT_BUTTON_LEFT, false);
        qemu_input_queue_btn(dcl.con, INPUT_BUTTON_RIGHT, false);
        qemu_input_queue_btn(dcl.con, INPUT_BUTTON_MIDDLE, false);
    });
}
@end



/*
 ------------------------------------------------------
    QemuCocoaAppController
 ------------------------------------------------------
*/
@interface QemuCocoaAppController : NSObject
                                       <NSWindowDelegate, NSApplicationDelegate>
{
    BOOL leavesFullScreenForBackground;
    CFTimeInterval wentToBackground;
}
- (void)doToggleFullScreen:(id)sender;
- (void)showQEMUDoc:(id)sender;
- (void)zoomToFit:(id) sender;
- (void)displayConsole:(id)sender;
- (void)pauseQEMU:(id)sender;
- (void)resumeQEMU:(id)sender;
- (void)displayPause;
- (void)removePause;
- (void)restartQEMU:(id)sender;
- (void)powerDownQEMU:(id)sender;
- (void)ejectDeviceMedia:(id)sender;
- (void)changeDeviceMedia:(id)sender;
- (BOOL)verifyQuit;
- (void)showWindow;
- (void)goToBackground;
- (void)runInBackground:(id)sender;
- (void)showWindowAsked:(NSNotification *)notification;
- (void)openDocumentation:(NSString *)filename;
- (IBAction) do_about_menu_item: (id) sender;
- (void)adjustSpeed:(id)sender;
@end

@implementation QemuCocoaAppController
- (id)initWithInitialResizable:(BOOL)resizable
{
    NSWindow *window;

    COCOA_DEBUG("QemuCocoaAppController: init\n");

    self = [super init];
    if (self) {

        zoom_to_fit = ![[NSUserDefaults standardUserDefaults] boolForKey:@"ActualSize"];

        // create a view and add it to the window
        /* Size in host points, not Retina pixels. Leave room for host chrome. */
        NSSize available = [[NSScreen mainScreen] visibleFrame].size;
        CGFloat initialWidth = MIN(1280., floor(available.width * .85));
        CGFloat initialHeight = MIN(800., floor(available.height * .85));
        cocoaView = [[QemuCocoaView alloc] initWithFrame:
            NSMakeRect(0., 0., MAX(320., initialWidth), MAX(240., initialHeight))];
        if(!cocoaView) {
            error_report("(cocoa) can't create a view");
            exit(1);
        }

        // create a window
        window = [[NSWindow alloc] initWithContentRect:[cocoaView frame]
            styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskClosable|
                      (resizable ? NSWindowStyleMaskResizable : 0)
            backing:NSBackingStoreBuffered defer:NO];
        if(!window) {
            error_report("(cocoa) can't create window");
            exit(1);
        }
        [window setAcceptsMouseMovedEvents:YES];
        [window setCollectionBehavior:NSWindowCollectionBehaviorFullScreenPrimary];
        [window setTitle:window_title()];
        WVMRoomView *room = [[[WVMRoomView alloc] initWithFrame:[cocoaView frame]] autorelease];
        [room setWantsLayer:YES];
        [room addSubview:cocoaView];
        [window setContentView:room];
        [window makeKeyAndOrderFront:self];
        [window center];
        [window setDelegate: self];

        /*
         * "Open Window" and `wvm start` ask for the window with this message (WVMKit, VM.showWindow). They also ask macOS to
         * activate this app, but macOS refuses that to a program that is not in front itself.
         */
        [[NSDistributedNotificationCenter defaultCenter] addObserver:self selector:@selector(showWindowAsked:)
            name:@"local.wwlinux.wvm.show-window" object:[NSString stringWithFormat:@"%d", getpid()]
            suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];

        /* Used for displaying pause on the screen */
        pauseLabel = [NSTextField new];
        [pauseLabel setBezeled:YES];
        [pauseLabel setDrawsBackground:YES];
        [pauseLabel setBackgroundColor: [NSColor whiteColor]];
        [pauseLabel setEditable:NO];
        [pauseLabel setSelectable:NO];
        [pauseLabel setStringValue: @"Paused"];
        [pauseLabel setFont: [NSFont fontWithName: @"Helvetica" size: 90]];
        [pauseLabel setTextColor: [NSColor blackColor]];
        [pauseLabel sizeToFit];
    }
    return self;
}

- (void) dealloc
{
    COCOA_DEBUG("QemuCocoaAppController: dealloc\n");

    [cocoaView release];

    [super dealloc];
}

- (void)applicationDidFinishLaunching: (NSNotification *) note
{
    COCOA_DEBUG("QemuCocoaAppController: applicationDidFinishLaunching\n");
    allow_events = true;
    [cocoaView updateVisibility];
}

- (void)applicationWillTerminate:(NSNotification *)aNotification
{
    COCOA_DEBUG("QemuCocoaAppController: applicationWillTerminate\n");

    with_bql(^{
        shutdown_action = SHUTDOWN_ACTION_POWEROFF;
        qemu_system_shutdown_request(SHUTDOWN_CAUSE_HOST_UI);
    });

    /*
     * Sleep here, because returning will cause OSX to kill us
     * immediately; the QEMU main loop will handle the shutdown
     * request and terminate the process.
     */
    [NSThread sleepForTimeInterval:INFINITY];
}

/* Windows also runs without its window, see windowShouldClose. */
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)theApplication
{
    return NO;
}

/* The window comes back with a click on the Dock icon, with Command-Tab and with "Open Window" in the WVM app, also when it was minimized:
 * with "Minimize windows into application icon" on, the Dock has no other place to click. */
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible
{
    [self showWindow];
    return NO;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification
{
    /* The question of windowShouldClose and a click on the yellow button make the app active, and that news can arrive after the window is gone. */
    if (CACurrentMediaTime() - wentToBackground > 1) {
        [self showWindow];
    }
}

- (void)showWindowAsked:(NSNotification *)notification
{
    NSWindow *window = [cocoaView window];
    [NSApp unhide:nil];
    [self showWindow];
    [window orderFrontRegardless];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)showWindow
{
    NSWindow *window = [cocoaView window];
    if ([window isMiniaturized]) {
        [window deminiaturize:self];
        [window makeKeyAndOrderFront:self]; /* the keyboard too */
    } else if (![window isVisible] && !leavesFullScreenForBackground) {
        [window makeKeyAndOrderFront:self];
    }
}

- (void)windowWillMiniaturize:(NSNotification *)notification
{
    wentToBackground = CACurrentMediaTime();
}

- (void)runInBackground:(id)sender
{
    [self goToBackground];
}

- (void)goToBackground
{
    NSWindow *window = [cocoaView window];
    if ([window styleMask] & NSWindowStyleMaskFullScreen) {
        /* A full screen window that just disappears leaves an empty space behind. windowDidExitFullScreen goes on. */
        leavesFullScreenForBackground = YES;
        [window toggleFullScreen:nil];
        return;
    }
    leavesFullScreenForBackground = NO;
    wentToBackground = CACurrentMediaTime();
    [window orderOut:nil];
    [NSApp hide:nil]; /* gives the keyboard back to the program that was in front before */
}

- (NSApplicationTerminateReply)applicationShouldTerminate:
                                                         (NSApplication *)sender
{
    COCOA_DEBUG("QemuCocoaAppController: applicationShouldTerminate\n");
    return [self verifyQuit];
}

- (void)windowDidChangeScreen:(NSNotification *)notification
{
    [cocoaView updateUIInfo];
}

- (void)windowDidChangeBackingProperties:(NSNotification *)notification
{
    [cocoaView updateUIInfo];
    [cocoaView windowSizeChanged];
}

- (void)windowDidEndLiveResize:(NSNotification *)notification
{
    [cocoaView sendWindowSize];
}

- (void)windowDidChangeOcclusionState:(NSNotification *)notification
{
    [cocoaView updateVisibility];
}

- (void)windowDidBecomeKey:(NSNotification *)notification
{
    tools_event("focus 1");
}

- (void)windowWillEnterFullScreen:(NSNotification *)notification
{
    [[cocoaView window] setContentResizeIncrements:NSMakeSize(1, 1)]; /* no fixed proportions: the window has to fill the screen */
}

- (void)windowDidEnterFullScreen:(NSNotification *)notification
{
    [fullScreenItem setTitle:@"Exit Full Screen"];
    [cocoaView place];
    if ([cocoaView holdsPointer]) {
        [cocoaView grabMouse];
    }
    [cocoaView sendWindowSize];
}

- (void)windowDidExitFullScreen:(NSNotification *)notification
{
    [fullScreenItem setTitle:@"Enter Full Screen"];
    [cocoaView resizeWindow];
    [cocoaView ungrabMouse];
    [cocoaView sendWindowSize];
    if (leavesFullScreenForBackground) {
        [self goToBackground];
    }
}

- (void)windowDidResize:(NSNotification *)notification
{
    [cocoaView updateUIInfo];
    [cocoaView windowSizeChanged];
}

/* Called when the user clicks on a window's close button. The window itself is never closed: it is hidden, or QEMU ends. */
- (BOOL)windowShouldClose:(id)sender
{
    COCOA_DEBUG("QemuCocoaAppController: windowShouldClose\n");
    NSAlert *alert = [[NSAlert new] autorelease];
    [alert setMessageText: [NSString stringWithFormat:@"Keep %@ running in the background?", vm_name() ?: @"the VM"]];
    [alert setInformativeText: @"Its programs go on without the window. To see it again, click this icon in the Dock, "
                                "or Open Window in the WVM app."];
    [alert addButtonWithTitle: @"Keep Running"];
    [alert addButtonWithTitle: @"Cancel"];
    [alert addButtonWithTitle: @"Shut Down"];
    switch ([alert runModal]) {
    case NSAlertFirstButtonReturn:
        [self goToBackground];
        break;
    case NSAlertThirdButtonReturn:
        with_bql(^{
            qemu_system_powerdown_request();
        });
        break;
    }
    return NO;
}

/*
 * Called when QEMU goes into the background. Note that
 * [-NSWindowDelegate windowDidResignKey:] is used here instead of
 * [-NSApplicationDelegate applicationWillResignActive:] because it cannot
 * detect that the window loses focus when the deck is clicked on macOS 13.2.1.
 */
- (void) windowDidResignKey: (NSNotification *)aNotification
{
    COCOA_DEBUG("%s\n", __func__);
    tools_event("focus 0");
    [cocoaView ungrabMouse];
    [cocoaView raiseAllKeys];
}

/* We abstract the method called by the Enter Fullscreen menu item
 * because Mac OS 10.7 and higher disables it. This is because of the
 * menu item's old selector's name toggleFullScreen:
 */
- (void) doToggleFullScreen:(id)sender
{
    [[cocoaView window] toggleFullScreen:sender];
}

- (void) setFullGrab:(id)sender
{
    COCOA_DEBUG("QemuCocoaAppController: setFullGrab\n");

    [cocoaView setFullGrab:sender];
}

/* Tries to find then open the specified filename */
- (void) openDocumentation: (NSString *) filename
{
    /* Where to look for local files */
    NSString *path_array[] = {@"../share/doc/qemu/", @"../doc/qemu/", @"docs/"};
    NSString *full_file_path;
    NSURL *full_file_url;

    /* iterate thru the possible paths until the file is found */
    int index;
    for (index = 0; index < ARRAY_SIZE(path_array); index++) {
        full_file_path = [[NSBundle mainBundle] executablePath];
        full_file_path = [full_file_path stringByDeletingLastPathComponent];
        full_file_path = [NSString stringWithFormat: @"%@/%@%@", full_file_path,
                          path_array[index], filename];
        full_file_url = [NSURL fileURLWithPath: full_file_path
                                   isDirectory: false];
        if ([[NSWorkspace sharedWorkspace] openURL: full_file_url] == YES) {
            return;
        }
    }

    /* If none of the paths opened a file */
    NSBeep();
    QEMU_Alert(@"Failed to open file");
}

- (void)showQEMUDoc:(id)sender
{
    COCOA_DEBUG("QemuCocoaAppController: showQEMUDoc\n");

    [self openDocumentation: @"index.html"];
}

- (void)zoomToFit:(id) sender
{
    zoom_to_fit = !zoom_to_fit;
    [[NSUserDefaults standardUserDefaults] setBool:!zoom_to_fit forKey:@"ActualSize"];
    [sender setState:zoom_to_fit ? NSControlStateValueOn : NSControlStateValueOff];
    [cocoaView resizeWindow];
}

/* Displays the console on the screen */
- (void)displayConsole:(id)sender
{
    with_bql(^{
        [cocoaView selectConsoleLocked:[sender tag]];
    });
}

/* Pause the guest */
- (void)pauseQEMU:(id)sender
{
    with_bql(^{
        qmp_stop(NULL);
    });
    [sender setEnabled: NO];
    [[[sender menu] itemWithTitle: @"Resume"] setEnabled: YES];
    [self displayPause];
}

/* Resume running the guest operating system */
- (void)resumeQEMU:(id) sender
{
    with_bql(^{
        qmp_cont(NULL);
    });
    [sender setEnabled: NO];
    [[[sender menu] itemWithTitle: @"Pause"] setEnabled: YES];
    [self removePause];
}

/* Displays the word pause on the screen */
- (void)displayPause
{
    /* Coordinates have to be calculated each time because the window can change its size */
    int xCoord, yCoord, width, height;
    xCoord = ([cocoaView frame].size.width - [pauseLabel frame].size.width)/2;
    yCoord = [cocoaView frame].size.height - [pauseLabel frame].size.height - ([pauseLabel frame].size.height * .5);
    width = [pauseLabel frame].size.width;
    height = [pauseLabel frame].size.height;
    [pauseLabel setFrame: NSMakeRect(xCoord, yCoord, width, height)];
    [cocoaView addSubview: pauseLabel];
}

/* Removes the word pause from the screen */
- (void)removePause
{
    [pauseLabel removeFromSuperview];
}

/* Restarts QEMU */
- (void)restartQEMU:(id)sender
{
    with_bql(^{
        qmp_system_reset(NULL);
    });
}

/* Powers down QEMU */
- (void)powerDownQEMU:(id)sender
{
    with_bql(^{
        qmp_system_powerdown(NULL);
    });
}

/* Ejects the media.
 * Uses sender's tag to figure out the device to eject.
 */
- (void)ejectDeviceMedia:(id)sender
{
    NSString * drive;
    drive = [sender representedObject];
    if(drive == nil) {
        NSBeep();
        QEMU_Alert(@"Failed to find drive to eject!");
        return;
    }

    __block Error *err = NULL;
    with_bql(^{
        qmp_eject([drive cStringUsingEncoding: NSASCIIStringEncoding],
                  NULL, false, false, &err);
    });
    handleAnyDeviceErrors(err);
}

/* Displays a dialog box asking the user to select an image file to load.
 * Uses sender's represented object value to figure out which drive to use.
 */
- (void)changeDeviceMedia:(id)sender
{
    /* Find the drive name */
    NSString * drive;
    drive = [sender representedObject];
    if(drive == nil) {
        NSBeep();
        QEMU_Alert(@"Could not find drive!");
        return;
    }

    /* Display the file open dialog */
    NSOpenPanel * openPanel;
    openPanel = [NSOpenPanel openPanel];
    [openPanel setCanChooseFiles: YES];
    [openPanel setAllowsMultipleSelection: NO];
    if([openPanel runModal] == NSModalResponseOK) {
        NSString * file = [[[openPanel URLs] objectAtIndex: 0] path];
        if(file == nil) {
            NSBeep();
            QEMU_Alert(@"Failed to convert URL to file path!");
            return;
        }

        __block Error *err = NULL;
        with_bql(^{
            qmp_blockdev_change_medium([drive cStringUsingEncoding:
                                                  NSASCIIStringEncoding],
                                       NULL,
                                       [file cStringUsingEncoding:
                                                 NSASCIIStringEncoding],
                                       "raw",
                                       true, false,
                                       false, 0,
                                       &err);
        });
        handleAnyDeviceErrors(err);
    }
}

/* Verifies if the user really wants to quit */
- (BOOL)verifyQuit
{
    /*
     * Ending the process is like pulling the power cord. Offer a clean guest
     * shutdown first; QEMU exits by itself once the guest has powered off.
     */
    NSAlert *alert = [NSAlert new];
    [alert autorelease];
    [alert setMessageText: [NSString stringWithFormat:@"Shut down %@?", vm_name() ?: @"the VM"]];
    [alert setInformativeText: @"Shut Down closes it properly; the window disappears when it is done. "
                                "Force Quit is like pulling the power cord and can damage files."];
    [alert addButtonWithTitle: @"Shut Down"];
    [alert addButtonWithTitle: @"Cancel"];
    NSButton *force = [alert addButtonWithTitle: @"Force Quit"];
    [force setHasDestructiveAction: YES];
    [force setKeyEquivalent: @""];
    NSModalResponse r = [alert runModal];
    if (r == NSAlertFirstButtonReturn) {
        with_bql(^{
            qemu_system_powerdown_request();
        });
        return NO;
    }
    return r == NSAlertThirdButtonReturn;
}

/* The action method for the About menu item */
- (IBAction) do_about_menu_item: (id) sender
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    char *icon_path_c = get_relocated_path(CONFIG_QEMU_ICONDIR "/hicolor/512x512/apps/qemu.png");
    NSString *icon_path = [NSString stringWithUTF8String:icon_path_c];
    g_free(icon_path_c);
    NSImage *icon = [[NSImage alloc] initWithContentsOfFile:icon_path];
    NSString *version = @"WVM, based on QEMU emulator version " QEMU_FULL_VERSION;
    /* The app is by wwlinux; the GPL asks to keep the notice of QEMU, which this program is. */
    NSString *copyright = @"\u00a9 2026 wwlinux\nQEMU: " QEMU_COPYRIGHT;
    NSDictionary *options;
    if (icon) {
        options = @{
            NSAboutPanelOptionApplicationIcon : icon,
            NSAboutPanelOptionApplicationVersion : version,
            @"Copyright" : copyright,
        };
        [icon release];
    } else {
        options = @{
            NSAboutPanelOptionApplicationVersion : version,
            @"Copyright" : copyright,
        };
    }
    [NSApp orderFrontStandardAboutPanelWithOptions:options];
    [pool release];
}

/* Used by the Speed menu items */
- (void)adjustSpeed:(id)sender
{
    int throttle_pct; /* throttle percentage */
    NSMenu *menu;

    menu = [sender menu];
    if (menu != nil)
    {
        /* Unselect the currently selected item */
        for (NSMenuItem *item in [menu itemArray]) {
            if (item.state == NSControlStateValueOn) {
                [item setState: NSControlStateValueOff];
                break;
            }
        }
    }

    // check the menu item
    [sender setState: NSControlStateValueOn];

    // get the throttle percentage
    throttle_pct = [sender tag];

    with_bql(^{
        cpu_throttle_set(throttle_pct);
    });
    COCOA_DEBUG("cpu throttling at %d%c\n", cpu_throttle_get_percentage(), '%');
}

@end

@interface QemuApplication : NSApplication
@end

@implementation QemuApplication
- (void)sendEvent:(NSEvent *)event
{
    COCOA_DEBUG("QemuApplication: sendEvent\n");
    if (![cocoaView handleEvent:event]) {
        [super sendEvent: event];
    }
}
@end

static void create_initial_menus(void)
{
    // Add menus
    NSMenu      *menu;
    NSMenuItem  *menuItem;

    [NSApp setMainMenu:[[NSMenu alloc] init]];
    [NSApp setServicesMenu:[[NSMenu alloc] initWithTitle:@"Services"]];

    // Application menu
    menu = [[NSMenu alloc] initWithTitle:@""];
    [menu addItemWithTitle:@"About WVM" action:@selector(do_about_menu_item:) keyEquivalent:@""]; // About WVM
    [menu addItem:[NSMenuItem separatorItem]]; //Separator
    menuItem = [menu addItemWithTitle:@"Services" action:nil keyEquivalent:@""];
    [menuItem setSubmenu:[NSApp servicesMenu]];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Hide WVM" action:@selector(hide:) keyEquivalent:@"h"]; //Hide WVM
    menuItem = (NSMenuItem *)[menu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"]; // Hide Others
    [menuItem setKeyEquivalentModifierMask:(NSEventModifierFlagOption|NSEventModifierFlagCommand)];
    [menu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""]; // Show All
    [menu addItem:[NSMenuItem separatorItem]]; //Separator
    [menu addItemWithTitle:@"Quit WVM" action:@selector(terminate:) keyEquivalent:@"q"];
    menuItem = [[NSMenuItem alloc] initWithTitle:@"Apple" action:nil keyEquivalent:@""];
    [menuItem setSubmenu:menu];
    [[NSApp mainMenu] addItem:menuItem];
    [NSApp performSelector:@selector(setAppleMenu:) withObject:menu]; // Workaround (this method is private since 10.4+)

    // Machine menu
    menu = [[NSMenu alloc] initWithTitle: @"Machine"];
    [menu setAutoenablesItems: NO];
    [menu addItem: [[[NSMenuItem alloc] initWithTitle: @"Pause" action: @selector(pauseQEMU:) keyEquivalent: @""] autorelease]];
    menuItem = [[[NSMenuItem alloc] initWithTitle: @"Resume" action: @selector(resumeQEMU:) keyEquivalent: @""] autorelease];
    [menu addItem: menuItem];
    [menuItem setEnabled: NO];
    [menu addItem: [NSMenuItem separatorItem]];
    [menu addItem: [[[NSMenuItem alloc] initWithTitle: @"Run in Background" action: @selector(runInBackground:) keyEquivalent: @""] autorelease]];
    [menu addItem: [NSMenuItem separatorItem]];
    [menu addItem: [[[NSMenuItem alloc] initWithTitle: @"Reset" action: @selector(restartQEMU:) keyEquivalent: @""] autorelease]];
    [menu addItem: [[[NSMenuItem alloc] initWithTitle: @"Power Down" action: @selector(powerDownQEMU:) keyEquivalent: @""] autorelease]];
    menuItem = [[[NSMenuItem alloc] initWithTitle: @"Machine" action:nil keyEquivalent:@""] autorelease];
    [menuItem setSubmenu:menu];
    [[NSApp mainMenu] addItem:menuItem];

    // View menu
    menu = [[NSMenu alloc] initWithTitle:@"View"];
    fullScreenItem = [[NSMenuItem alloc] initWithTitle:@"Enter Full Screen" action:@selector(doToggleFullScreen:) keyEquivalent:@"f"];
    [menu addItem: fullScreenItem];
    menuItem = [[[NSMenuItem alloc] initWithTitle:@"Zoom To Fit" action:@selector(zoomToFit:) keyEquivalent:@""] autorelease];
    [menuItem setState: zoom_to_fit ? NSControlStateValueOn : NSControlStateValueOff];
    [menu addItem: menuItem];
    menuItem = [[[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""] autorelease];
    [menuItem setSubmenu:menu];
    [[NSApp mainMenu] addItem:menuItem];

    // Speed menu
    menu = [[NSMenu alloc] initWithTitle:@"Speed"];

    // Add the rest of the Speed menu items
    int p, percentage, throttle_pct;
    for (p = 10; p >= 0; p--)
    {
        percentage = p * 10 > 1 ? p * 10 : 1; // prevent a 0% menu item

        menuItem = [[[NSMenuItem alloc]
                   initWithTitle: [NSString stringWithFormat: @"%d%%", percentage] action:@selector(adjustSpeed:) keyEquivalent:@""] autorelease];

        if (percentage == 100) {
            [menuItem setState: NSControlStateValueOn];
        }

        /* Calculate the throttle percentage */
        throttle_pct = -1 * percentage + 100;

        [menuItem setTag: throttle_pct];
        [menu addItem: menuItem];
    }
    menuItem = [[[NSMenuItem alloc] initWithTitle:@"Speed" action:nil keyEquivalent:@""] autorelease];
    [menuItem setSubmenu:menu];
    [[NSApp mainMenu] addItem:menuItem];

    // Window menu
    menu = [[NSMenu alloc] initWithTitle:@"Window"];
    [menu addItem: [[[NSMenuItem alloc] initWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"] autorelease]]; // Miniaturize
    menuItem = [[[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""] autorelease];
    [menuItem setSubmenu:menu];
    [[NSApp mainMenu] addItem:menuItem];
    [NSApp setWindowsMenu:menu];

    // Help menu
    menu = [[NSMenu alloc] initWithTitle:@"Help"];
    [menu addItem: [[[NSMenuItem alloc] initWithTitle:@"QEMU Documentation" action:@selector(showQEMUDoc:) keyEquivalent:@"?"] autorelease]]; // QEMU Help
    menuItem = [[[NSMenuItem alloc] initWithTitle:@"Window" action:nil keyEquivalent:@""] autorelease];
    [menuItem setSubmenu:menu];
    [[NSApp mainMenu] addItem:menuItem];
}

/* Returns a name for a given console */
static NSString * getConsoleName(QemuConsole * console)
{
    g_autofree char *label = qemu_console_get_label(console);

    return [NSString stringWithUTF8String:label];
}

/* Add an entry to the View menu for each console */
static void add_console_menu_entries(void)
{
    NSMenu *menu;
    NSMenuItem *menuItem;
    int index = 0;

    menu = [[[NSApp mainMenu] itemWithTitle:@"View"] submenu];

    [menu addItem:[NSMenuItem separatorItem]];

    while (qemu_console_lookup_by_index(index) != NULL) {
        menuItem = [[[NSMenuItem alloc] initWithTitle: getConsoleName(qemu_console_lookup_by_index(index))
                                               action: @selector(displayConsole:) keyEquivalent: @""] autorelease];
        [menuItem setTag: index];
        [menu addItem: menuItem];
        index++;
    }
}

/* Make menu items for all removable devices.
 * Each device is given an 'Eject' and 'Change' menu item.
 */
static void addRemovableDevicesMenuItems(void)
{
    NSMenu *menu;
    NSMenuItem *menuItem;
    BlockInfoList *currentDevice, *pointerToFree;
    NSString *deviceName;

    currentDevice = qmp_query_block(false, false, NULL);
    pointerToFree = currentDevice;

    menu = [[[NSApp mainMenu] itemWithTitle:@"Machine"] submenu];

    // Add a separator between related groups of menu items
    [menu addItem:[NSMenuItem separatorItem]];

    // Set the attributes to the "Removable Media" menu item
    NSString *titleString = @"Removable Media";
    NSMutableAttributedString *attString=[[NSMutableAttributedString alloc] initWithString:titleString];
    NSColor *newColor = [NSColor blackColor];
    NSFontManager *fontManager = [NSFontManager sharedFontManager];
    NSFont *font = [fontManager fontWithFamily:@"Helvetica"
                                          traits:NSBoldFontMask|NSItalicFontMask
                                          weight:0
                                            size:14];
    [attString addAttribute:NSFontAttributeName value:font range:NSMakeRange(0, [titleString length])];
    [attString addAttribute:NSForegroundColorAttributeName value:newColor range:NSMakeRange(0, [titleString length])];
    [attString addAttribute:NSUnderlineStyleAttributeName value:[NSNumber numberWithInt: 1] range:NSMakeRange(0, [titleString length])];

    // Add the "Removable Media" menu item
    menuItem = [NSMenuItem new];
    [menuItem setAttributedTitle: attString];
    [menuItem setEnabled: NO];
    [menu addItem: menuItem];

    /* Loop through all the block devices in the emulator */
    while (currentDevice) {
        deviceName = [[NSString stringWithFormat: @"%s", currentDevice->value->device] retain];

        if(currentDevice->value->removable) {
            menuItem = [[NSMenuItem alloc] initWithTitle: [NSString stringWithFormat: @"Change %s...", currentDevice->value->device]
                                                  action: @selector(changeDeviceMedia:)
                                           keyEquivalent: @""];
            [menu addItem: menuItem];
            [menuItem setRepresentedObject: deviceName];
            [menuItem autorelease];

            menuItem = [[NSMenuItem alloc] initWithTitle: [NSString stringWithFormat: @"Eject %s", currentDevice->value->device]
                                                  action: @selector(ejectDeviceMedia:)
                                           keyEquivalent: @""];
            [menu addItem: menuItem];
            [menuItem setRepresentedObject: deviceName];
            [menuItem autorelease];
        }
        currentDevice = currentDevice->next;
    }
    qapi_free_BlockInfoList(pointerToFree);
}

static void cocoa_mouse_mode_change_notify(Notifier *notifier, void *data)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [cocoaView notifyMouseModeChange];
    });
}

static Notifier mouse_mode_change_notifier = {
    .notify = cocoa_mouse_mode_change_notify
};

@interface QemuCocoaPasteboardTypeOwner : NSObject<NSPasteboardTypeOwner>
@end

@implementation QemuCocoaPasteboardTypeOwner

- (void)pasteboard:(NSPasteboard *)sender provideDataForType:(NSPasteboardType)type
{
    if (type != NSPasteboardTypeString) {
        return;
    }

    with_bql(^{
        QemuClipboardInfo *info = qemu_clipboard_info_ref(cbinfo);
        qemu_event_reset(&cbevent);
        qemu_clipboard_request(info, QEMU_CLIPBOARD_TYPE_TEXT);

        while (info == cbinfo &&
               info->types[QEMU_CLIPBOARD_TYPE_TEXT].available &&
               info->types[QEMU_CLIPBOARD_TYPE_TEXT].data == NULL) {
            bql_unlock();
            qemu_event_wait(&cbevent);
            bql_lock();
        }

        if (info == cbinfo) {
            NSData *data = [[NSData alloc] initWithBytes:info->types[QEMU_CLIPBOARD_TYPE_TEXT].data
                                           length:info->types[QEMU_CLIPBOARD_TYPE_TEXT].size];
            [sender setData:data forType:NSPasteboardTypeString];
            [data release];
        }

        qemu_clipboard_info_unref(info);
    });
}

@end

static void cocoa_clipboard_notify(Notifier *notifier, void *data);
static void cocoa_clipboard_request(QemuClipboardInfo *info,
                                    QemuClipboardType type);

static QemuClipboardPeer cbpeer = {
    .name = "cocoa",
    .notifier = { .notify = cocoa_clipboard_notify },
    .request = cocoa_clipboard_request
};

static void cocoa_clipboard_update_info(QemuClipboardInfo *info)
{
    if (info->owner == &cbpeer || info->selection != QEMU_CLIPBOARD_SELECTION_CLIPBOARD) {
        return;
    }

    if (info != cbinfo) {
        NSAutoreleasePool * pool = [[NSAutoreleasePool alloc] init];
        qemu_clipboard_info_unref(cbinfo);
        cbinfo = qemu_clipboard_info_ref(info);
        cbchangecount = [[NSPasteboard generalPasteboard] declareTypes:@[NSPasteboardTypeString] owner:cbowner];
        [pool release];
    }

    qemu_event_set(&cbevent);
}

static void cocoa_clipboard_notify(Notifier *notifier, void *data)
{
    QemuClipboardNotify *notify = data;

    switch (notify->type) {
    case QEMU_CLIPBOARD_UPDATE_INFO:
        cocoa_clipboard_update_info(notify->info);
        return;
    case QEMU_CLIPBOARD_RESET_SERIAL:
        /* ignore */
        return;
    }
}

static void cocoa_clipboard_request(QemuClipboardInfo *info,
                                    QemuClipboardType type)
{
    NSAutoreleasePool *pool;
    NSData *text;

    switch (type) {
    case QEMU_CLIPBOARD_TYPE_TEXT:
        pool = [[NSAutoreleasePool alloc] init];
        text = [[NSPasteboard generalPasteboard] dataForType:NSPasteboardTypeString];
        if (text) {
            qemu_clipboard_set_data(&cbpeer, info, type,
                                    [text length], [text bytes], true);
        }
        [pool release];
        break;
    default:
        break;
    }
}

static int cocoa_main(void)
{
    COCOA_DEBUG("Main thread: entering OSX run loop\n");
    [NSApp run];
    COCOA_DEBUG("Main thread: left OSX run loop, which should never happen\n");

    abort();
}



#pragma mark qemu
/* A frame of the graphics card is ready, or it stopped making them. Any thread may call this. */
static void cocoa_frame_ready(void)
{
    if (qatomic_xchg(&frame_announced, true)) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        qatomic_set(&frame_announced, false);
        smp_mb();
        [cocoaView showFrame];
    });
}

static void cocoa_update(DisplayChangeListener *dcl,
                         int x, int y, int w, int h)
{
    if (cocoa_metal_active || qemu_metal_zc_is_active()) {
        return;
    }
    COCOA_DEBUG("qemu_cocoa: cocoa_update\n");

    dispatch_async(dispatch_get_main_queue(), ^{
        NSRect rect = NSMakeRect(x, [cocoaView gscreen].height - y - h, w, h);
        [cocoaView setNeedsDisplayInRect:NSInsetRect(rect, -1, -1)]; /* smoothing also changes the pixels next to it */
    });
}

static void cocoa_switch(DisplayChangeListener *dcl,
                         DisplaySurface *surface)
{
    cocoa_metal_active = false;
    pixman_image_t *image = surface->image;

    COCOA_DEBUG("qemu_cocoa: cocoa_switch\n");

    // The DisplaySurface will be freed as soon as this callback returns.
    // We take a reference to the underlying pixman image here so it does
    // not disappear from under our feet; the switchSurface method will
    // deref the old image when it is done with it.
    pixman_image_ref(image);

    dispatch_async(dispatch_get_main_queue(), ^{
        [cocoaView switchSurface:image];
    });
}

static void cocoa_refresh(DisplayChangeListener *dcl)
{
    NSAutoreleasePool * pool = [[NSAutoreleasePool alloc] init];

    COCOA_DEBUG("qemu_cocoa: cocoa_refresh\n");
    if (!cocoa_metal_active) {
        qemu_console_hw_update(dcl->con);
    }
    if (qemu_metal_zc_has_new_frame(qatomic_read(&frame_sequence))) {
        cocoa_frame_ready(); /* usually it is on the screen already; this is for one that macOS did not take */
    }

    if (cbchangecount != [[NSPasteboard generalPasteboard] changeCount]) {
        qemu_clipboard_info_unref(cbinfo);
        cbinfo = qemu_clipboard_info_new(&cbpeer, QEMU_CLIPBOARD_SELECTION_CLIPBOARD);
        if ([[NSPasteboard generalPasteboard] availableTypeFromArray:@[NSPasteboardTypeString]]) {
            cbinfo->types[QEMU_CLIPBOARD_TYPE_TEXT].available = true;
        }
        qemu_clipboard_update(cbinfo);
        cbchangecount = [[NSPasteboard generalPasteboard] changeCount];
        qemu_event_set(&cbevent);
    }

    [pool release];
}

static void cocoa_metal_scanout(DisplayChangeListener *dcl, void *texture,
                                void (*done)(void *), void *opaque)
{
    cocoa_metal_active = true;
    id<MTLTexture> retained = [(id<MTLTexture>)texture retain];
    dispatch_async(dispatch_get_main_queue(), ^{
        [cocoaView presentMetal:retained done:done opaque:opaque];
        [retained release];
    });
}

static void cocoa_mouse_set(DisplayChangeListener *dcl, int x, int y, bool on)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [cocoaView setMouseX:x y:y on:on];
    });
}

static void cocoa_cursor_define(DisplayChangeListener *dcl, QEMUCursor *cursor)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        BQL_LOCK_GUARD();
        [cocoaView setCursor:qemu_console_get_cursor(dcl->con)];
    });
}

static void cocoa_display_init(DisplayState *ds, DisplayOptions *opts)
{
    NSAutoreleasePool * pool = [[NSAutoreleasePool alloc] init];

    COCOA_DEBUG("qemu_cocoa: cocoa_display_init\n");

    // Pull this console process up to being a fully-fledged graphical
    // app with a menubar and Dock icon
    ProcessSerialNumber psn = { 0, kCurrentProcess };
    TransformProcessType(&psn, kProcessTransformToForegroundApplication);

    [QemuApplication sharedApplication];

    /* Without this macOS slows a program down whose windows nobody sees (App Nap), and Windows with it. The Mac may still go to sleep. */
    [[[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical
                                                    reason:@"The VM is running"] retain];

    // Create an Application controller
    QemuCocoaAppController *controller = [[QemuCocoaAppController alloc]
        initWithInitialResizable:opts->u.cocoa.has_zoom_to_fit && opts->u.cocoa.zoom_to_fit];
    [NSApp setDelegate:controller];

    /* if fullscreen mode is to be used */
    if (opts->has_full_screen && opts->full_screen) {
        [[cocoaView window] toggleFullScreen: nil];
    }
    if (opts->u.cocoa.has_full_grab && opts->u.cocoa.full_grab) {
        [controller setFullGrab: nil];
    }

    if (opts->has_show_cursor && opts->show_cursor) {
        cursor_hide = 0;
    }
    if (opts->u.cocoa.has_swap_opt_cmd) {
        swap_opt_cmd = opts->u.cocoa.swap_opt_cmd;
    }

    if (opts->u.cocoa.has_left_command_key && !opts->u.cocoa.left_command_key) {
        left_command_key_enabled = 0;
    }

    if (opts->u.cocoa.has_zoom_to_fit && opts->u.cocoa.zoom_to_fit) {
        [cocoaView window].styleMask |= NSWindowStyleMaskResizable;
    }

    if (opts->u.cocoa.has_zoom_interpolation && opts->u.cocoa.zoom_interpolation) {
        always_smooth = true;
    }

    create_initial_menus();
    /*
     * Create the menu entries which depend on QEMU state (for consoles
     * and removable devices). These make calls back into QEMU functions,
     * which is OK because at this point we know that the second thread
     * holds the BQL and is synchronously waiting for us to
     * finish.
     */
    add_console_menu_entries();
    addRemovableDevicesMenuItems();

    qemu_console_register_listener(qemu_console_lookup_default(),
                                   &dcl, &dcl_ops);
    kbd = qkbd_state_init(dcl.con);
    qemu_add_mouse_mode_change_notifier(&mouse_mode_change_notifier);
    [cocoaView notifyMouseModeChange];
    [cocoaView updateUIInfo];

    qemu_metal_zc_set_notify_cb(cocoa_frame_ready);
    qemu_metal_zc_set_frontend_ready(true);

    qemu_event_init(&cbevent, false);
    cbowner = [[QemuCocoaPasteboardTypeOwner alloc] init];
    qemu_clipboard_peer_register(&cbpeer);

    [pool release];

    /*
     * The Cocoa UI will run the NSApplication runloop on the main thread
     * rather than the default Core Foundation one.
     */
    qemu_main = cocoa_main;
}

static void cocoa_display_cleanup(void)
{
    if (!kbd) {
        return;
    }

    qemu_metal_zc_set_frontend_ready(false);
    qemu_metal_zc_set_notify_cb(NULL);
    qemu_console_unregister_listener(&dcl);
    g_clear_pointer(&kbd, qkbd_state_free);
    qemu_remove_mouse_mode_change_notifier(&mouse_mode_change_notifier);
    qemu_clipboard_peer_unregister(&cbpeer);
    g_clear_pointer(&cbinfo, qemu_clipboard_info_unref);
    qemu_event_destroy(&cbevent);
    [cbowner release];
    cbowner = nil;
}

static QemuDisplay qemu_display_cocoa = {
    .type       = DISPLAY_TYPE_COCOA,
    .init       = cocoa_display_init,
    .cleanup    = cocoa_display_cleanup,
};

static void register_cocoa(void)
{
    qemu_display_register(&qemu_display_cocoa);
}

type_init(register_cocoa);
