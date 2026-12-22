#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdio.h>

static void draw_icon(CGContextRef ctx, CGFloat size) {
    CGFloat s = size / 1024.0;
    CGContextSaveGState(ctx);
    CGContextScaleCTM(ctx, s, s);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

    // Standard macOS squircle geometry (824x824 centered in 1024x1024, matching ClipBar & QuietBar)
    CGRect sqRect = CGRectMake(100.0, 100.0, 824.0, 824.0);
    CGFloat radius = 186.0;
    CGPathRef sqPath = CGPathCreateWithRoundedRect(sqRect, radius, radius, NULL);

    // 1. Soft outer drop shadow
    CGContextSaveGState(ctx);
    CGColorRef shadowColor = CGColorCreateSRGB(0.0, 0.0, 0.0, 0.38);
    CGContextSetShadowWithColor(ctx, CGSizeMake(0.0, -14.0 * s), 26.0 * s, shadowColor);
    CGContextSetRGBFillColor(ctx, 0.09, 0.095, 0.11, 1.0);
    CGContextAddPath(ctx, sqPath);
    CGContextFillPath(ctx);
    CGColorRelease(shadowColor);
    CGContextRestoreGState(ctx);

    // 2. Obsidian vertical gradient background
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, sqPath);
    CGContextClip(ctx);

    CGFloat bgComps[8] = {
        0.165, 0.175, 0.215, 1.0,
        0.072, 0.078, 0.100, 1.0
    };
    CGGradientRef bgGrad = CGGradientCreateWithColorComponents(cs, bgComps, NULL, 2);
    CGContextDrawLinearGradient(ctx, bgGrad, CGPointMake(512, 924), CGPointMake(512, 100), 0);
    CGGradientRelease(bgGrad);

    // Subtle top sheen
    CGFloat sheenComps[8] = {
        1.0, 1.0, 1.0, 0.075,
        1.0, 1.0, 1.0, 0.00
    };
    CGGradientRef sheen = CGGradientCreateWithColorComponents(cs, sheenComps, NULL, 2);
    CGContextDrawRadialGradient(ctx, sheen, CGPointMake(512, 830), 0, CGPointMake(512, 760), 560, 0);
    CGGradientRelease(sheen);

    // Apple-blue ambient glow behind split divider
    CGFloat glowComps[8] = {
        0.04, 0.52, 1.0, 0.30,
        0.04, 0.52, 1.0, 0.00
    };
    CGGradientRef blueGlow = CGGradientCreateWithColorComponents(cs, glowComps, NULL, 2);
    CGContextDrawRadialGradient(ctx, blueGlow, CGPointMake(512, 512), 0, CGPointMake(512, 512), 360, 0);
    CGGradientRelease(blueGlow);

    // 3. Left Main Window Pane (luminous frosted slate card)
    CGRect leftPane = CGRectMake(204.0, 248.0, 276.0, 528.0);
    CGPathRef lpPath = CGPathCreateWithRoundedRect(leftPane, 52.0, 52.0, NULL);
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, lpPath);
    CGContextClip(ctx);
    CGFloat paneComps[8] = {
        0.24, 0.27, 0.33, 0.96,
        0.14, 0.16, 0.20, 0.98
    };
    CGGradientRef paneGrad = CGGradientCreateWithColorComponents(cs, paneComps, NULL, 2);
    CGContextDrawLinearGradient(ctx, paneGrad, CGPointMake(342, 776), CGPointMake(342, 248), 0);
    CGContextRestoreGState(ctx);

    CGContextSetRGBStrokeColor(ctx, 0.92, 0.96, 1.0, 0.42);
    CGContextSetLineWidth(ctx, 7.5);
    CGContextAddPath(ctx, lpPath);
    CGContextStrokePath(ctx);
    CGPathRelease(lpPath);

    // Window traffic-light dots + subtle content bars on Left Pane
    CGContextSetRGBFillColor(ctx, 1.0, 0.37, 0.34, 0.95);
    CGContextAddArc(ctx, 254.0, 728.0, 11.0, 0, 2.0 * M_PI, 0); CGContextFillPath(ctx);
    CGContextSetRGBFillColor(ctx, 1.0, 0.74, 0.18, 0.95);
    CGContextAddArc(ctx, 288.0, 728.0, 11.0, 0, 2.0 * M_PI, 0); CGContextFillPath(ctx);
    CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.95);
    CGContextAddArc(ctx, 322.0, 728.0, 11.0, 0, 2.0 * M_PI, 0); CGContextFillPath(ctx);

    CGRect lBar1 = CGRectMake(244.0, 624.0, 196.0, 26.0);
    CGPathRef lb1 = CGPathCreateWithRoundedRect(lBar1, 13.0, 13.0, NULL);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.24);
    CGContextAddPath(ctx, lb1); CGContextFillPath(ctx); CGPathRelease(lb1);

    CGRect lBar2 = CGRectMake(244.0, 566.0, 146.0, 22.0);
    CGPathRef lb2 = CGPathCreateWithRoundedRect(lBar2, 11.0, 11.0, NULL);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.14);
    CGContextAddPath(ctx, lb2); CGContextFillPath(ctx); CGPathRelease(lb2);

    // 4. Right Top & Right Bottom Split Panes (3-pane showcase!)
    CGRect rtPane = CGRectMake(544.0, 534.0, 276.0, 242.0);
    CGPathRef rtPath = CGPathCreateWithRoundedRect(rtPane, 48.0, 48.0, NULL);
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, rtPath);
    CGContextClip(ctx);
    CGContextDrawLinearGradient(ctx, paneGrad, CGPointMake(682, 776), CGPointMake(682, 534), 0);
    CGContextRestoreGState(ctx);
    CGContextSetRGBStrokeColor(ctx, 0.92, 0.96, 1.0, 0.38);
    CGContextSetLineWidth(ctx, 7.5);
    CGContextAddPath(ctx, rtPath);
    CGContextStrokePath(ctx);
    CGPathRelease(rtPath);

    CGRect rbPane = CGRectMake(544.0, 248.0, 276.0, 242.0);
    CGPathRef rbPath = CGPathCreateWithRoundedRect(rbPane, 48.0, 48.0, NULL);
    CGContextSaveGState(ctx);
    CGContextAddPath(ctx, rbPath);
    CGContextClip(ctx);
    CGContextDrawLinearGradient(ctx, paneGrad, CGPointMake(682, 490), CGPointMake(682, 248), 0);
    CGContextRestoreGState(ctx);
    CGContextSetRGBStrokeColor(ctx, 0.92, 0.96, 1.0, 0.38);
    CGContextSetLineWidth(ctx, 7.5);
    CGContextAddPath(ctx, rbPath);
    CGContextStrokePath(ctx);
    CGPathRelease(rbPath);
    CGGradientRelease(paneGrad);

    // Subtle right horizontal divider pill
    CGRect hPill = CGRectMake(636.0, 504.0, 92.0, 16.0);
    CGPathRef hp = CGPathCreateWithRoundedRect(hPill, 8.0, 8.0, NULL);
    CGContextSetRGBFillColor(ctx, 0.60, 0.78, 1.0, 0.65);
    CGContextAddPath(ctx, hp); CGContextFillPath(ctx); CGPathRelease(hp);

    // 5. Hero Glowing Apple-Blue Chrome-Style Vertical Divider & Center Grip Pill
    CGContextSaveGState(ctx);
    CGColorRef divGlow = CGColorCreateSRGB(0.04, 0.52, 1.0, 0.65);
    CGContextSetShadowWithColor(ctx, CGSizeZero, 24.0 * s, divGlow);
    CGRect vLine = CGRectMake(504.0, 260.0, 16.0, 504.0);
    CGPathRef vl = CGPathCreateWithRoundedRect(vLine, 8.0, 8.0, NULL);
    CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.96);
    CGContextAddPath(ctx, vl);
    CGContextFillPath(ctx);
    CGPathRelease(vl);

    // Center Chrome Split View drag capsule
    CGRect vPill = CGRectMake(494.0, 422.0, 36.0, 180.0);
    CGPathRef vp = CGPathCreateWithRoundedRect(vPill, 18.0, 18.0, NULL);
    CGContextSetRGBFillColor(ctx, 0.16, 0.62, 1.0, 1.0);
    CGContextAddPath(ctx, vp);
    CGContextFillPath(ctx);
    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.65);
    CGContextSetLineWidth(ctx, 5.0);
    CGContextAddPath(ctx, vp);
    CGContextStrokePath(ctx);
    CGPathRelease(vp);
    CGColorRelease(divGlow);
    CGContextRestoreGState(ctx);

    // Crisp white inner grip mark inside capsule
    CGRect grip = CGRectMake(508.0, 474.0, 8.0, 76.0);
    CGPathRef gp = CGPathCreateWithRoundedRect(grip, 4.0, 4.0, NULL);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.94);
    CGContextAddPath(ctx, gp);
    CGContextFillPath(ctx);
    CGPathRelease(gp);

    CGContextRestoreGState(ctx);

    // Inner squircle specular rim
    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.16);
    CGContextSetLineWidth(ctx, 5.0);
    CGContextAddPath(ctx, sqPath);
    CGContextStrokePath(ctx);

    CGPathRelease(sqPath);
    CGColorSpaceRelease(cs);
    CGContextRestoreGState(ctx);
}

static BOOL write_png(NSString *path, size_t px) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:(NSInteger)px
                      pixelsHigh:(NSInteger)px
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:0
                    bitsPerPixel:0];
    NSGraphicsContext *gctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gctx];
    CGContextRef ctx = gctx.CGContext;
    CGContextClearRect(ctx, CGRectMake(0, 0, (CGFloat)px, (CGFloat)px));
    draw_icon(ctx, (CGFloat)px);
    [NSGraphicsContext restoreGraphicsState];

    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png writeToFile:path atomically:YES];
}

int main(int argc, const char *argv[]) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <iconset_dir> <docs_icon_png>\n", argv[0]);
        return 1;
    }
    @autoreleasepool {
        NSString *dir = [NSString stringWithUTF8String:argv[1]];
        NSString *docPng = [NSString stringWithUTF8String:argv[2]];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];

        struct { const char *name; size_t px; } specs[] = {
            { "icon_16x16.png",      16 },
            { "icon_16x16@2x.png",   32 },
            { "icon_32x32.png",      32 },
            { "icon_32x32@2x.png",   64 },
            { "icon_128x128.png",   128 },
            { "icon_128x128@2x.png",256 },
            { "icon_256x256.png",   256 },
            { "icon_256x256@2x.png",512 },
            { "icon_512x512.png",   512 },
            { "icon_512x512@2x.png",1024 }
        };

        for (size_t i = 0; i < sizeof(specs) / sizeof(specs[0]); i++) {
            NSString *p = [dir stringByAppendingPathComponent:[NSString stringWithUTF8String:specs[i].name]];
            if (!write_png(p, specs[i].px)) {
                fprintf(stderr, "Failed writing %s\n", p.UTF8String);
                return 1;
            }
        }
        if (!write_png(docPng, 512)) {
            fprintf(stderr, "Failed writing %s\n", docPng.UTF8String);
            return 1;
        }
    }
    return 0;
}
