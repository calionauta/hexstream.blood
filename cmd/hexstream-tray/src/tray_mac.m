// Minimal macOS NSStatusItem shim for hexstream-tray (follows anomalyco/switchblade pattern).
// Keeps the app Accessory (no Dock icon), renders a crisp CoreGraphics hexagon mark + state dot
// with zero PNG assets, hosts a right-click NSMenu, and wakes Blood's ui.app event loop via
// NSEventTypeApplicationDefined (zero idle polling).
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum {
    TRAY_ACT_NONE = 0u,
    TRAY_ACT_TOGGLE = 1u,
    TRAY_ACT_PAUSE_RESUME = 2u,
    TRAY_ACT_CHECK_UPDATE = 3u,
    TRAY_ACT_OPEN_LOGS = 4u,
    TRAY_ACT_QUIT = 5u,
};

enum {
    TRAY_VIS_STOPPED = 0u,
    TRAY_VIS_PAUSED = 1u,
    TRAY_VIS_STANDBY = 2u,
    TRAY_VIS_RECORDING = 3u,
    TRAY_VIS_ERROR = 4u,
};

typedef struct {
    uint32_t action;
    double anchor_x;
    double anchor_y;
} TrayActionEvent;

#define ACTION_QUEUE_CAP 32u
static const CGFloat kPanelW = 340.0;

static pthread_mutex_t g_tray_mu = PTHREAD_MUTEX_INITIALIZER;
static TrayActionEvent g_queue[ACTION_QUEUE_CAP];
static uint32_t g_q_head = 0u;
static uint32_t g_q_count = 0u;

static NSStatusItem *g_status_item = nil;
static id g_target = nil;
static NSMenu *g_context_menu = nil;
static NSMenuItem *g_pause_item = nil;
static dispatch_source_t g_sigterm_src = nil;
static dispatch_source_t g_sigint_src = nil;
static uint32_t g_last_vis = TRAY_VIS_STOPPED;
static uint32_t g_last_has_update = 0u;
static uint32_t g_last_paused = 0u;

static void post_ui_wakeup(void) {
    if (!NSApp) return;
    NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                     location:NSZeroPoint
                                modifierFlags:0
                                    timestamp:0
                                 windowNumber:0
                                      context:nil
                                      subtype:0
                                        data1:0
                                        data2:0];
    if (ev) [NSApp postEvent:ev atStart:NO];
}

static void enqueue_action(uint32_t action, double ax, double ay) {
    pthread_mutex_lock(&g_tray_mu);
    if (g_q_count < ACTION_QUEUE_CAP) {
        uint32_t idx = (g_q_head + g_q_count) % ACTION_QUEUE_CAP;
        g_queue[idx].action = action;
        g_queue[idx].anchor_x = ax;
        g_queue[idx].anchor_y = ay;
        g_q_count++;
    }
    pthread_mutex_unlock(&g_tray_mu);
    dispatch_async(dispatch_get_main_queue(), ^{ post_ui_wakeup(); });
}

// Returns (panel_x, panel_top_y) centered below the status bar button so Blood can subtract
// the dynamic popover height while keeping the top edge glued beneath the menu bar.
static void compute_panel_anchor(NSStatusBarButton *btn, double *out_x, double *out_y) {
    *out_x = 120.0;
    *out_y = 800.0;
    if (!btn || !btn.window) return;
    NSRect btn_screen = [btn.window convertRectToScreen:btn.frame];
    NSScreen *scr = btn.window.screen ?: NSScreen.mainScreen;
    NSRect vis = scr ? scr.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat x = btn_screen.origin.x + (btn_screen.size.width - kPanelW) * 0.5;
    CGFloat top_y = btn_screen.origin.y - 6.0;
    if (x < vis.origin.x + 10.0) x = vis.origin.x + 10.0;
    if (x + kPanelW > vis.origin.x + vis.size.width - 10.0) {
        x = vis.origin.x + vis.size.width - kPanelW - 10.0;
    }
    CGFloat max_top_y = vis.origin.y + vis.size.height - 6.0;
    if (top_y > max_top_y) top_y = max_top_y;
    *out_x = (double)x;
    *out_y = (double)top_y;
}

static NSColor *state_dot_color(uint32_t vis) {
    switch (vis) {
        case TRAY_VIS_RECORDING: return [NSColor systemRedColor];
        case TRAY_VIS_STANDBY: return [NSColor systemGreenColor];
        case TRAY_VIS_ERROR: return [NSColor systemOrangeColor];
        case TRAY_VIS_PAUSED:
        default: return [NSColor secondaryLabelColor];
    }
}

static NSImage *draw_status_image(uint32_t vis, uint32_t has_update) {
    bool use_template = (vis == TRAY_VIS_STOPPED || vis == TRAY_VIS_PAUSED) && has_update == 0u;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(18.0, 18.0) flipped:NO drawingHandler:^BOOL(NSRect dst) {
        CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
        if (!ctx) return NO;
        const CGFloat cx = dst.origin.x + dst.size.width * 0.5;
        const CGFloat cy = dst.origin.y + dst.size.height * 0.5;
        const CGFloat r = 6.5;
        CGMutablePathRef hex = CGPathCreateMutable();
        for (int i = 0; i < 6; i++) {
            CGFloat angle = (CGFloat)(M_PI / 3.0 * (double)i - M_PI / 2.0);
            CGFloat px = cx + cos(angle) * r;
            CGFloat py = cy + sin(angle) * r;
            if (i == 0) CGPathMoveToPoint(hex, NULL, px, py);
            else CGPathAddLineToPoint(hex, NULL, px, py);
        }
        CGPathCloseSubpath(hex);
        NSColor *stroke_color = use_template ? [NSColor blackColor] : [NSColor labelColor];
        CGContextSetStrokeColorWithColor(ctx, stroke_color.CGColor);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextAddPath(ctx, hex);
        CGContextStrokePath(ctx);
        CGPathRelease(hex);

        NSColor *dot = use_template ? [NSColor blackColor] : state_dot_color(vis);
        CGContextSetFillColorWithColor(ctx, dot.CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(cx - 2.3, cy - 2.3, 4.6, 4.6));

        if (has_update != 0u) {
            CGContextSetFillColorWithColor(ctx, [NSColor systemBlueColor].CGColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(dst.origin.x + dst.size.width - 5.2,
                                                       dst.origin.y + dst.size.height - 5.2, 4.6, 4.6));
        }
        return YES;
    }];
    [img setTemplate:use_template];
    return img;
}

@interface HexstreamTrayTarget : NSObject
- (void)onButtonClick:(id)sender;
- (void)onOpenPanel:(id)sender;
- (void)onPauseResume:(id)sender;
- (void)onCheckUpdate:(id)sender;
- (void)onOpenLogs:(id)sender;
- (void)onQuit:(id)sender;
@end

@implementation HexstreamTrayTarget
- (void)onButtonClick:(id)sender {
    (void)sender;
    NSEvent *ev = NSApp.currentEvent;
    BOOL right_click = ev && (ev.type == NSEventTypeRightMouseUp ||
                              ev.type == NSEventTypeRightMouseDown ||
                              (ev.modifierFlags & NSEventModifierFlagControl) != 0);
    if (right_click && g_status_item && g_status_item.button && g_context_menu) {
        if (g_pause_item) {
            g_pause_item.title = (g_last_paused != 0u) ? @"Resume Bridge" : @"Pause Bridge";
        }
        [g_context_menu popUpMenuPositioningItem:nil
                                      atLocation:NSMakePoint(0.0, g_status_item.button.bounds.size.height + 4.0)
                                          inView:g_status_item.button];
        return;
    }
    double ax = 0.0, ay = 0.0;
    compute_panel_anchor(g_status_item ? g_status_item.button : nil, &ax, &ay);
    enqueue_action(TRAY_ACT_TOGGLE, ax, ay);
}
- (void)onOpenPanel:(id)sender {
    (void)sender;
    double ax = 0.0, ay = 0.0;
    compute_panel_anchor(g_status_item ? g_status_item.button : nil, &ax, &ay);
    enqueue_action(TRAY_ACT_TOGGLE, ax, ay);
}
- (void)onPauseResume:(id)sender { (void)sender; enqueue_action(TRAY_ACT_PAUSE_RESUME, 0.0, 0.0); }
- (void)onCheckUpdate:(id)sender { (void)sender; enqueue_action(TRAY_ACT_CHECK_UPDATE, 0.0, 0.0); }
- (void)onOpenLogs:(id)sender { (void)sender; enqueue_action(TRAY_ACT_OPEN_LOGS, 0.0, 0.0); }
- (void)onQuit:(id)sender { (void)sender; enqueue_action(TRAY_ACT_QUIT, 0.0, 0.0); }
@end

static void apply_state_on_main(uint32_t vis, NSString *tip, uint32_t has_update, uint32_t paused) {
    g_last_vis = vis;
    g_last_has_update = has_update;
    g_last_paused = paused;
    if (!g_status_item || !g_status_item.button) return;
    NSStatusBarButton *btn = g_status_item.button;
    btn.image = draw_status_image(vis, has_update);
    btn.toolTip = tip;
    btn.accessibilityLabel = tip;
}

static dispatch_source_t install_signal_source(int sig) {
    signal(sig, SIG_IGN);
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)sig, 0uL, dispatch_get_main_queue());
    if (!src) {
        signal(sig, SIG_DFL);
        return nil;
    }
    dispatch_source_set_event_handler(src, ^{
        enqueue_action(TRAY_ACT_QUIT, 0.0, 0.0);
    });
    dispatch_resume(src);
    return src;
}

static void clear_signal_source(dispatch_source_t __strong *slot, int sig) {
    if (slot && *slot) {
        dispatch_source_cancel(*slot);
        *slot = nil;
    }
    signal(sig, SIG_DFL);
}

uint64_t hexstream_tray_init(void) {
    if (![NSThread isMainThread]) return 0uLL;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSApp.running) [NSApp finishLaunching];
        if (g_status_item) return 1uLL;

        HexstreamTrayTarget *target = [[HexstreamTrayTarget alloc] init];
        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Hexstream"];
        NSMenuItem *open_it = [menu addItemWithTitle:@"Open Panel" action:@selector(onOpenPanel:) keyEquivalent:@""];
        open_it.target = target;
        NSMenuItem *pause_it = [menu addItemWithTitle:@"Pause Bridge" action:@selector(onPauseResume:) keyEquivalent:@""];
        pause_it.target = target;
        NSMenuItem *upd_it = [menu addItemWithTitle:@"Check for Updates" action:@selector(onCheckUpdate:) keyEquivalent:@""];
        upd_it.target = target;
        NSMenuItem *logs_it = [menu addItemWithTitle:@"Open Logs" action:@selector(onOpenLogs:) keyEquivalent:@""];
        logs_it.target = target;
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *quit_it = [menu addItemWithTitle:@"Quit Hexstream" action:@selector(onQuit:) keyEquivalent:@"q"];
        quit_it.keyEquivalentModifierMask = NSEventModifierFlagCommand;
        quit_it.target = target;

        NSStatusItem *item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
        if (!item || !item.button) return 0uLL;
        item.button.target = target;
        item.button.action = @selector(onButtonClick:);
        [item.button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

        g_target = target;
        g_context_menu = menu;
        g_pause_item = pause_it;
        g_status_item = item;
        g_sigterm_src = install_signal_source(SIGTERM);
        g_sigint_src = install_signal_source(SIGINT);
        apply_state_on_main(TRAY_VIS_STOPPED, @"Hexstream", 0u, 0u);
    }
    return 1uLL;
}

void hexstream_tray_set_state(
    uint32_t visual_state,
    const uint8_t *tooltip_ptr,
    size_t tooltip_len,
    uint32_t has_update,
    uint32_t paused
) {
    NSString *tip = @"Hexstream";
    if (tooltip_ptr && tooltip_len > 0u) {
        NSString *parsed = [[NSString alloc] initWithBytes:tooltip_ptr length:tooltip_len encoding:NSUTF8StringEncoding];
        if (parsed && parsed.length > 0u) tip = parsed;
    }
    if ([NSThread isMainThread]) {
        @autoreleasepool { apply_state_on_main(visual_state, tip, has_update, paused); }
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool { apply_state_on_main(visual_state, tip, has_update, paused); }
    });
}

uint32_t hexstream_tray_poll_action(double *anchor_x, double *anchor_y) {
    TrayActionEvent ev = { TRAY_ACT_NONE, 0.0, 0.0 };
    pthread_mutex_lock(&g_tray_mu);
    if (g_q_count > 0u) {
        ev = g_queue[g_q_head];
        g_q_head = (g_q_head + 1u) % ACTION_QUEUE_CAP;
        g_q_count--;
    }
    pthread_mutex_unlock(&g_tray_mu);
    if (anchor_x) *anchor_x = ev.anchor_x;
    if (anchor_y) *anchor_y = ev.anchor_y;
    return ev.action;
}

void hexstream_tray_wake(void) {
    if ([NSThread isMainThread]) {
        @autoreleasepool { post_ui_wakeup(); }
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool { post_ui_wakeup(); }
    });
}

void hexstream_tray_shutdown(void) {
    if (![NSThread isMainThread]) return;
    @autoreleasepool {
        clear_signal_source(&g_sigterm_src, SIGTERM);
        clear_signal_source(&g_sigint_src, SIGINT);
        if (g_status_item) {
            if (g_status_item.button) {
                g_status_item.button.target = nil;
                g_status_item.button.action = NULL;
            }
            [[NSStatusBar systemStatusBar] removeStatusItem:g_status_item];
            g_status_item = nil;
        }
        g_context_menu = nil;
        g_pause_item = nil;
        g_target = nil;
    }
}
