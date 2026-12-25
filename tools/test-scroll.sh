#!/bin/zsh
# test-scroll.sh : the trackpad code of src/qemu/ui/cocoa.m with real scroll events of the Mac, without a window and without a VM.
set -euo pipefail
root=${0:A:h:h}; tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
sed -n '/^- (void) handlePreciseScroll:/,/^}/p' "$root/src/qemu/ui/cocoa.m" > "$tmp/method.m"
[[ -s $tmp/method.m ]] || { print "FAIL  handlePreciseScroll is not in cocoa.m"; exit 1 }
cat > "$tmp/test.m" <<'END'
#import <Cocoa/Cocoa.h>
#define INPUT_SCROLL_CLICK 120
enum { INPUT_AXIS_X, INPUT_AXIS_Y };
static struct { void *con; } dcl;
static int sum[2], calls;
static void qemu_input_queue_scroll(void *con, int axis, int value) { sum[axis] += value; calls += value != 0; }
@interface T : NSView { @public struct { int width, height; } screen; }
- (void)handlePreciseScroll:(NSEvent *)event;
@end
@implementation T
#include "method.m"
@end
static T *view;
static void scroll(int dy, int dx, int phase, int momentum, CGEventFlags flags) {
    CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, dy, dx);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventScrollPhase, phase);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventMomentumPhase, momentum);
    CGEventSetFlags(e, flags);
    NSEvent *n = [NSEvent eventWithCGEvent:e];
    if (![n hasPreciseScrollingDeltas]) { printf("FAIL  the event is not precise\n"); exit(1); }
    [view handlePreciseScroll:n];
    CFRelease(e);
}
static int bad;
static void check(const char *what, int x, int y) {
    bool ok = abs(sum[INPUT_AXIS_X] - x) <= 1 && abs(sum[INPUT_AXIS_Y] - y) <= 1; // what is left over goes to the next event
    printf("%s  %s: %d right, %d up, in %d parts%s\n", ok ? "pass" : "FAIL", what, sum[INPUT_AXIS_X], sum[INPUT_AXIS_Y], calls, ok ? "" : " (wrong)");
    bad |= !ok; sum[0] = sum[1] = calls = 0;
}
int main(void) {
    @autoreleasepool {
        enum { began = 1, changed = 2, ended = 4, on = 1, going = 2, done = 3 };
        view = [[T alloc] initWithFrame:NSMakeRect(0, 0, 1920, 1080)];
        view->screen.width = 1920; view->screen.height = 1080;
        scroll(-1, 0, began, 0, 0); for (int i = 0; i < 99; i++) scroll(-1, 0, changed, 0, 0); scroll(0, 0, ended, 0, 0);
        check("100 points down, one at a time", 0, -120);
        scroll(-2, 0, began, 0, 0); for (int i = 0; i < 50; i++) scroll(-4, i & 1, changed, 0, 0); scroll(0, 0, ended, 0, 0);
        scroll(-30, 0, 0, on, 0); for (int i = 30; i > 0; i--) scroll(-i, 0, 0, going, 0); scroll(0, 0, 0, done, 0);
        check("down with a shaking finger, then the run-out", 0, -(202 + 30 + 465) * 120 / 100);
        scroll(1, -5, began, 0, 0); for (int i = 0; i < 19; i++) scroll(1, -5, changed, 0, 0); scroll(0, 0, ended, 0, 0);
        check("sideways", 120, 0);
        scroll(-10, 0, began, 0, 0); scroll(0, 0, ended, 0, 0); scroll(-50, 0, 0, on, kCGEventFlagMaskControl);
        check("Control pressed during the run-out", 0, -12);
        scroll(-10, 0, began, 0, kCGEventFlagMaskControl); scroll(0, 0, ended, 0, kCGEventFlagMaskControl);
        check("Control held while the fingers move", 0, -12);
        [view setFrameSize:NSMakeSize(960, 540)];
        scroll(-50, 0, began, 0, 0); scroll(0, 0, ended, 0, 0);
        check("a window of half the size", 0, -120);
    }
    return bad;
}
END
xcrun clang -fobjc-arc -Wall -O1 -framework Cocoa -I"$tmp" "$tmp/test.m" -o "$tmp/test"
"$tmp/test" && print "scroll: all passed"
