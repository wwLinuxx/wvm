// wvm-tools: the Mac side of VMware Tools for one running VM. start-vm starts it next to QEMU and it ends with QEMU.
// It runs as its own process, so that a fault here cannot take Windows down.
//
//   wvm-tools --socket DIR --pid PID [--clipboard on|off] [--share NAME=PATH]... [--fit on|off] [--size WxH]
//   wvm-tools --window-size      print the size in pixels that the VM window gets on this screen, for example 2784x1656
//
// DIR gets two sockets. "vmport" is the VMware Tools channel, which QEMU opens (VIM_VMPORT_SOCKET). "events" takes one datagram
// per event of the window in ui/cocoa.m: "size WIDTH HEIGHT" of the window in pixels, "screen WIDTH HEIGHT" when Windows changed its
// resolution, "focus 1", "focus 0", and "clock" to set the clock of Windows.
//
// The scale (150 %) is not sent from here. Tools 13.1.10 answers OK to such a request and does nothing on Windows 11 25H2: Windows
// stores the monitor's SetId without a terminating zero, and desktopEvents.dll reads on into the memory behind it. Windows keeps the
// scale that was chosen in its own Settings.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#import "VIMVMwareToolsController.h"

static void say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSDateFormatter *clock = [NSDateFormatter new];
    clock.dateFormat = @"HH:mm:ss";
    fprintf(stderr, "%s wvm-tools: %s\n", [clock stringFromDate:NSDate.date].UTF8String, text.UTF8String);
}

// The graphics driver takes widths in steps of 8 and even heights.
static CGSize guestSize(CGFloat width, CGFloat height) {
    return CGSizeMake(MIN(MAX(floor(width / 8) * 8, 800), 5120), MIN(MAX(floor(height / 2) * 2, 600), 2880));
}

@interface Tools : NSObject
@property VIMVMwareToolsController *controller;
@property BOOL fit;
@property CGSize window;
@property BOOL focused;
@property NSInteger pasteboardCount;
@property NSString *lastState;
@property NSArray<NSString *> *lastApps;
@end

@implementation Tools {
    int _events;
    dispatch_source_t _source;
}

- (BOOL)listenIn:(NSString *)directory {
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    NSString *path = [directory stringByAppendingPathComponent:@"events"];
    if (strlcpy(address.sun_path, path.fileSystemRepresentation, sizeof address.sun_path) >= sizeof address.sun_path)
        return NO;
    unlink(address.sun_path);
    _events = socket(AF_UNIX, SOCK_DGRAM, 0);
    if (_events < 0 || bind(_events, (struct sockaddr *)&address, sizeof address))
        return NO;
    chmod(address.sun_path, 0600);
    fcntl(_events, F_SETFL, O_NONBLOCK);
    _source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_events, 0, dispatch_get_main_queue());
    __weak Tools *weak = self;
    dispatch_source_set_event_handler(_source, ^{ [weak readEvents]; });
    dispatch_resume(_source);
    return YES;
}

- (void)readEvents {
    char text[64];
    ssize_t length;
    while ((length = recv(_events, text, sizeof text - 1, 0)) > 0) {
        text[length] = 0;
        unsigned width, height;
        int focus;
        if (sscanf(text, "size %u %u", &width, &height) == 2 && width <= 16384 && height <= 16384) {
            CGSize size = guestSize(width, height);
            if (!CGSizeEqualToSize(size, self.window)) {
                self.window = size;
                [self fitWindow];
            }
        } else if (sscanf(text, "screen %u %u", &width, &height) == 2) {
            [self.controller noteGuestDisplayWidth:width height:height];
        } else if (!strcmp(text, "clock")) {
            [self setGuestClock];
        } else if (sscanf(text, "focus %d", &focus) == 1) {
            self.focused = focus != 0;
            // Into the VM: what was copied on the Mac. Out of it: what was copied in Windows.
            [self.controller setWindowFocused:self.focused];
            self.pasteboardCount = WVMPasteboard().changeCount;
        }
    }
}

- (void)fitWindow {
    if (!self.fit || self.window.width < 1 || !self.controller.connected)
        return;
    if (!CGSizeEqualToSize(self.controller.guestScreenSize, self.window)) {
        say(@"asking Windows for %.0fx%.0f", self.window.width, self.window.height);
        [self.controller requestGuestResolution:self.window];
    }
}

// Something copied on the Mac while the VM window stays in front, for example a screenshot or a copy on the phone.
- (void)checkPasteboard {
    if (!self.focused || WVMPasteboard().changeCount == self.pasteboardCount)
        return;
    self.pasteboardCount = WVMPasteboard().changeCount;
    [self.controller syncHostClipboardIfNeeded];
}

// The VM's clock stands still while the Mac sleeps.
- (void)setGuestClock {
    [self.controller sendTCLOCommand:[@"Time_Synchronize 1" dataUsingEncoding:NSUTF8StringEncoding] toApp:@"toolbox" timeout:10
                          completion:^(NSData *reply, NSError *error) {
        say(@"setting the clock of Windows: %@", error ? error.localizedDescription : @"ok");
    }];
}

- (void)stateChanged {
    // The window gets its size while Windows still starts; the wish goes out once Tools can hear it.
    NSArray<NSString *> *apps = self.controller.identifiedTCLOApps;
    if (![apps isEqual:self.lastApps]) {
        self.lastApps = apps;
        [self fitWindow];
    }
    CGSize screen = self.controller.guestScreenSize;
    NSString *state = [NSString stringWithFormat:@"%@, Tools: %@, Windows screen %.0fx%.0f",
        self.controller.connected ? @"connected" : @"waiting for the VM",
        [self.controller.identifiedTCLOApps componentsJoinedByString:@" + "], screen.width, screen.height];
    if ([state isEqual:self.lastState])
        return;
    self.lastState = state;
    say(@"%@", state);
}
@end

static int usage(void) {
    fprintf(stderr, "usage: wvm-tools --socket DIR --pid PID [--clipboard on|off] [--share NAME=PATH]... [--fit on|off] [--size WxH]\n"
                    "       wvm-tools --window-size\n");
    return 64;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyProhibited;
        if (argc == 2 && !strcmp(argv[1], "--window-size")) {
            // The same share of the screen as resizeWindow in ui/cocoa.m.
            NSScreen *screen = NSScreen.mainScreen;
            NSSize room = screen.visibleFrame.size;
            CGFloat pixels = screen.backingScaleFactor;
            CGSize size = guestSize(room.width * .92 * pixels, (room.height - 40) * .92 * pixels);
            printf("%.0fx%.0f\n", size.width, size.height);
            return 0;
        }

        NSString *directory = nil;
        pid_t vm = 0;
        BOOL clipboard = YES;
        NSMutableArray<NSString *> *shares = [NSMutableArray array];
        Tools *tools = [Tools new];
        for (int i = 1; i < argc; i += 2) {
            if (i + 1 == argc)
                return usage();
            NSString *key = @(argv[i]), *value = @(argv[i + 1]);
            if (!value)
                return usage();
            if ([key isEqual:@"--socket"]) directory = value;
            else if ([key isEqual:@"--pid"]) vm = value.intValue;
            else if ([key isEqual:@"--clipboard"]) clipboard = [value isEqual:@"on"];
            else if ([key isEqual:@"--fit"]) tools.fit = [value isEqual:@"on"];
            else if ([key isEqual:@"--size"]) { // for a VM without a window, which would tell its size
                unsigned width, height;
                if (sscanf(argv[i + 1], "%ux%u", &width, &height) != 2 || width > 16384 || height > 16384)
                    return usage();
                tools.window = guestSize(width, height);
            }
            else if ([key isEqual:@"--share"]) [shares addObject:value];
            else return usage();
        }
        if (!directory || vm <= 1)
            return usage();

        NSError *error = nil;
        VIMVMwareToolsController *controller = [[VIMVMwareToolsController alloc] initWithSocketDirectory:directory error:&error];
        if (!controller) {
            say(@"cannot start: %@", error.localizedDescription);
            return 1;
        }
        tools.controller = controller;
        [controller loadConfiguration:@{@"SharedFoldersEnabled": @(shares.count > 0), @"ClipboardSyncEnabled": @(clipboard),
                                        @"DragAndDropEnabled": @NO, @"AutoFitEnabled": @(tools.fit)}];
        for (NSString *share in shares) {
            NSRange mark = [share rangeOfString:@"="];
            if (mark.location == NSNotFound)
                return usage();
            NSString *name = [share substringToIndex:mark.location], *path = [share substringFromIndex:NSMaxRange(mark)];
            if ([controller addSharedFolderNamed:name path:path readOnly:NO error:&error])
                say(@"sharing %@ as \\\\vmware-host\\Shared Folders\\%@", path, name);
            else
                say(@"cannot share %@: %@", path, error.localizedDescription);
        }
        if (![tools listenIn:directory]) {
            say(@"cannot listen for window events: %s", strerror(errno));
            return 1;
        }
        controller.onStateChanged = ^{ [tools stateChanged]; };
        controller.onDisplayReset = ^{ [tools fitWindow]; };

        dispatch_source_t end = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)vm, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
        dispatch_source_set_event_handler(end, ^{
            [controller stop];
            unlink([directory stringByAppendingPathComponent:@"events"].fileSystemRepresentation);
            rmdir(directory.fileSystemRepresentation);
            exit(0);
        });
        dispatch_resume(end);
        if (kill(vm, 0) && errno == ESRCH)
            return 0;

        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) { [tools checkPasteboard]; }];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [tools setGuestClock]; });
            }];
        [NSApp run];
    }
    return 0;
}
