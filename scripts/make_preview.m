#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import "../src/SBEngine.h"
#import "../src/SBPopover.h"
#import "../src/SBWindowManager.h"
#include <stdio.h>
#include <string.h>

static void fill_rr(CGContextRef ctx, CGRect r, CGFloat rad) {
    CGPathRef p = CGPathCreateWithRoundedRect(r, rad, rad, NULL);
    CGContextAddPath(ctx, p);
    CGContextFillPath(ctx);
    CGPathRelease(p);
}

static void stroke_rr(CGContextRef ctx, CGRect r, CGFloat rad, CGFloat lw) {
    CGPathRef p = CGPathCreateWithRoundedRect(r, rad, rad, NULL);
    CGContextSetLineWidth(ctx, lw);
    CGContextAddPath(ctx, p);
    CGContextStrokePath(ctx);
    CGPathRelease(p);
}

static void draw_str(CGContextRef ctx, NSString *s, CGPoint pt, CGFloat size, BOOL bold, CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    CTFontRef f = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, size, NULL);
    CGColorRef col = CGColorCreateSRGB(r, g, b, a);
    NSDictionary *attrs = @{
        (__bridge id)kCTFontAttributeName: (__bridge id)f,
        (__bridge id)kCTForegroundColorAttributeName: (__bridge id)col
    };
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:s attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    CGContextSetTextPosition(ctx, pt.x, pt.y);
    CTLineDraw(line, ctx);
    CFRelease(line);
    CGColorRelease(col);
    CFRelease(f);
}

static void draw_mock_window(CGContextRef ctx, CGRect r, NSString *title, NSString *subtitle, BOOL activeAccent) {
    CGContextSetRGBFillColor(ctx, 0.11, 0.12, 0.15, 0.96);
    fill_rr(ctx, r, 10.0);
    CGContextSetRGBStrokeColor(ctx, activeAccent ? 0.04 : 1.0, activeAccent ? 0.52 : 1.0, 1.0, activeAccent ? 0.45 : 0.14);
    stroke_rr(ctx, r, 10.0, 1.1);

    // Titlebar
    CGRect tb = CGRectMake(r.origin.x, NSMaxY(r) - 26.0, r.size.width, 26.0);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.04);
    CGContextFillRect(ctx, CGRectMake(tb.origin.x + 1, tb.origin.y, tb.size.width - 2, 1));

    // Traffic lights
    CGFloat cy = NSMaxY(r) - 13.0;
    CGContextSetRGBFillColor(ctx, 1.0, 0.37, 0.34, 0.88);
    CGContextAddArc(ctx, r.origin.x + 14.0, cy, 4.2, 0, 6.28318, 0); CGContextFillPath(ctx);
    CGContextSetRGBFillColor(ctx, 1.0, 0.74, 0.18, 0.88);
    CGContextAddArc(ctx, r.origin.x + 28.0, cy, 4.2, 0, 6.28318, 0); CGContextFillPath(ctx);
    CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.88);
    CGContextAddArc(ctx, r.origin.x + 42.0, cy, 4.2, 0, 6.28318, 0); CGContextFillPath(ctx);

    draw_str(ctx, title, CGPointMake(r.origin.x + 56.0, cy - 4.0), 11.0, YES, 0.94, 0.95, 0.98, 0.92);
    draw_str(ctx, subtitle, CGPointMake(r.origin.x + 16.0, NSMaxY(r) - 52.0), 10.5, NO, 0.65, 0.70, 0.78, 0.88);

    // Abstract UI code/doc bars
    CGFloat y = NSMaxY(r) - 76.0;
    CGFloat widths[5] = { 0.72, 0.56, 0.84, 0.44, 0.64 };
    for (int i = 0; i < 5 && y > r.origin.y + 18.0; i++, y -= 18.0) {
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, (i == 0) ? 0.11 : 0.06);
        fill_rr(ctx, CGRectMake(r.origin.x + 16.0, y, (r.size.width - 32.0) * widths[i], 8.0), 4.0);
    }
}

int main(int argc, const char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <out_preview_png>\n", argv[0]);
        return 1;
    }

    @autoreleasepool {
        [NSApplication sharedApplication];

        // Build realistic sample state for real SBPopoverView snapshot
        SBPopoverState st;
        memset(&st, 0, sizeof(st));
        st.config = sb_layout_default_config(SBLayout3MainLeft, 8, 4);
        st.config.ratios[0] = 0.60;
        st.config.ratios[1] = 0.50;
        st.splitActive = YES;
        st.canUndo = YES;
        st.accessibilityTrusted = YES;
        st.showDividers = YES;
        st.resizeMode = SBResizeModeLive;
        st.magneticSnap = YES;
        st.launchAtLoginAvailable = YES;
        st.launchAtLoginEnabled = YES;
        strlcpy(st.displayLabel, "Built-in Retina", sizeof(st.displayLabel));
        strlcpy(st.versionText, "v1.0.0", sizeof(st.versionText));

        SBWindowInfo *w1 = [[SBWindowInfo alloc] init];
        w1.appName = @"Chrome"; w1.windowTitle = @"Pull Requests · SplitBar"; w1.cgWindowId = 1;
        SBWindowInfo *w2 = [[SBWindowInfo alloc] init];
        w2.appName = @"Terminal"; w2.windowTitle = @"zsh — make universal && make test"; w2.cgWindowId = 2;
        SBWindowInfo *w3 = [[SBWindowInfo alloc] init];
        w3.appName = @"Notes"; w3.windowTitle = @"Release Checklist v1.0.0"; w3.cgWindowId = 3;
        SBWindowInfo *w4 = [[SBWindowInfo alloc] init];
        w4.appName = @"Finder"; w4.windowTitle = @"SplitBar"; w4.cgWindowId = 4;

        NSArray<SBWindowInfo *> *wins = @[w1, w2, w3, w4];
        NSArray *slots = @[w1, w2, w3, w4];

        SBCustomPresetStore presets;
        sb_presets_init(&presets);
        SBLayoutConfig cp1 = sb_layout_default_config(SBLayout3MainLeft, 8, 4);
        cp1.ratios[0] = 0.60; cp1.ratios[1] = 0.50;
        sb_presets_add(&presets, "Code + Term + Notes", &cp1);
        SBLayoutConfig cp2 = sb_layout_default_config(SBLayout2Cols, 8, 4);
        cp2.ratios[0] = 0.65;
        sb_presets_add(&presets, "65/35 Reading", &cp2);

        CGFloat popW = [SBPopoverView popoverWidth];
        CGFloat popH = [SBPopoverView popoverHeightForBanner:NO savedCount:presets.count];
        SBPopoverView *pv = [[SBPopoverView alloc] initWithFrame:NSMakeRect(0, 0, popW, popH)
                                                           state:&st
                                                         windows:wins
                                                   assignedSlots:slots
                                                         presets:&presets];
        CGImageRef popImg = [pv renderSnapshotWithScale:2.0 dark:YES];

        // Composite 1180 x 560 pt (@2x = 2360 x 1120 px) dark macOS showcase
        CGFloat W = 1180.0, H = 560.0, S = 2.0;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)(W * S), (size_t)(H * S), 8, (size_t)(W * S) * 4, cs,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextScaleCTM(ctx, S, S);
        CGContextSetAllowsAntialiasing(ctx, true);

        // Background obsidian gradient + soft blue glow
        CGFloat bgC[8] = { 0.055, 0.062, 0.088, 1.0,  0.032, 0.036, 0.052, 1.0 };
        CGGradientRef bgG = CGGradientCreateWithColorComponents(cs, bgC, NULL, 2);
        CGContextDrawLinearGradient(ctx, bgG, CGPointMake(0, H), CGPointMake(W, 0), 0);
        CGGradientRelease(bgG);

        CGFloat glC[8] = { 0.04, 0.52, 1.0, 0.22,  0.04, 0.52, 1.0, 0.0 };
        CGGradientRef glG = CGGradientCreateWithColorComponents(cs, glC, NULL, 2);
        CGContextDrawRadialGradient(ctx, glG, CGPointMake(410, 280), 0, CGPointMake(410, 280), 420, 0);
        CGGradientRelease(glG);

        // Left: Stylized macOS Display showing Chrome-Style 3-Window Split with live blue divider
        CGRect desk = CGRectMake(36.0, 56.0, 710.0, 448.0);
        CGContextSetRGBFillColor(ctx, 0.075, 0.085, 0.115, 0.95);
        fill_rr(ctx, desk, 14.0);
        CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.14);
        stroke_rr(ctx, desk, 14.0, 1.2);

        // macOS Menu bar strip inside desktop mockup
        CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.05);
        CGContextFillRect(ctx, CGRectMake(desk.origin.x + 1, NSMaxY(desk) - 24.0, desk.size.width - 2, 23.0));
        draw_str(ctx, @"SplitBar  ·  3-Window Split (60 / 40)", CGPointMake(desk.origin.x + 16.0, NSMaxY(desk) - 16.5), 10.5, YES, 0.90, 0.93, 0.98, 0.85);
        draw_str(ctx, @"⌃⌥Space", CGPointMake(NSMaxX(desk) - 66.0, NSMaxY(desk) - 16.5), 10.0, NO, 0.65, 0.72, 0.85, 0.75);

        // Split workspace inside desktop (60% Left, 40% Right split 50/50)
        CGRect work = CGRectMake(desk.origin.x + 12.0, desk.origin.y + 12.0, desk.size.width - 24.0, desk.size.height - 46.0);
        CGFloat gap = 10.0;
        CGFloat lw = round((work.size.width - gap) * 0.60);
        CGFloat rw = work.size.width - gap - lw;
        CGFloat rh = round((work.size.height - gap) * 0.50);

        CGRect p1 = CGRectMake(work.origin.x, work.origin.y, lw, work.size.height);
        CGRect p2 = CGRectMake(work.origin.x + lw + gap, work.origin.y + rh + gap, rw, work.size.height - rh - gap);
        CGRect p3 = CGRectMake(work.origin.x + lw + gap, work.origin.y, rw, rh);

        draw_mock_window(ctx, p1, @"1 · Chrome", @"github.com/mustafasahin0/SplitBar", YES);
        draw_mock_window(ctx, p2, @"2 · Terminal", @"make test -> 187 passed, 0 failed · 0.0% idle CPU", NO);
        draw_mock_window(ctx, p3, @"3 · Notes", @"Drag any divider live · Double-click to equalize", NO);

        // Glowing Apple-Blue Chrome-style vertical divider + pill handle
        CGFloat vx = work.origin.x + lw + gap * 0.5;
        CGContextSaveGState(ctx);
        CGColorRef blueGlow = CGColorCreateSRGB(0.04, 0.52, 1.0, 0.75);
        CGContextSetShadowWithColor(ctx, CGSizeZero, 14.0, blueGlow);
        CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.90);
        CGContextFillRect(ctx, CGRectMake(vx - 1.5, work.origin.y + 6.0, 3.0, work.size.height - 12.0));
        fill_rr(ctx, CGRectMake(vx - 3.5, CGRectGetMidY(work) - 32.0, 7.0, 64.0), 3.5);
        CGColorRelease(blueGlow);
        CGContextRestoreGState(ctx);

        // Right subtle horizontal divider pill
        CGFloat hy = work.origin.y + rh + gap * 0.5;
        CGContextSetRGBFillColor(ctx, 0.75, 0.85, 1.0, 0.50);
        fill_rr(ctx, CGRectMake(p2.origin.x + rw * 0.5 - 22.0, hy - 2.0, 44.0, 4.0), 2.0);

        // Live floating ratio drag badge beside divider ("60% │ 40%")
        CGRect badge = CGRectMake(vx + 14.0, CGRectGetMidY(work) + 12.0, 92.0, 26.0);
        CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.96);
        fill_rr(ctx, badge, 13.0);
        CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.35);
        stroke_rr(ctx, badge, 13.0, 1.0);
        draw_str(ctx, @"60% │ 40%", CGPointMake(badge.origin.x + 15.0, badge.origin.y + 8.5), 11.5, YES, 1.0, 1.0, 1.0, 0.98);

        // Right: Real SBPopoverView rendered cleanly with soft drop shadow
        if (popImg) {
            CGRect popDest = CGRectMake(780.0, round((H - popH) * 0.5), popW, popH);
            CGContextSaveGState(ctx);
            CGColorRef sh = CGColorCreateSRGB(0.0, 0.0, 0.0, 0.55);
            CGContextSetShadowWithColor(ctx, CGSizeMake(0, -10.0), 28.0, sh);
            CGContextDrawImage(ctx, popDest, popImg);
            CGColorRelease(sh);
            CGContextRestoreGState(ctx);
            CGImageRelease(popImg);
        }

        CGImageRef finalImg = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);

        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:finalImg];
        CGImageRelease(finalImg);
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *outPath = [NSString stringWithUTF8String:argv[1]];
        if (![png writeToFile:outPath atomically:YES]) {
            fprintf(stderr, "Failed to write %s\n", argv[1]);
            return 1;
        }
    }
    return 0;
}
