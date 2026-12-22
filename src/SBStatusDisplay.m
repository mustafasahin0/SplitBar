#import "SBStatusDisplay.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>

@implementation SBStatusDisplayView {
    CGImageRef   _idleIcon;
    CGImageRef   _active2Icon;
    CGImageRef   _active3Icon;
    CGImageRef   _active4Icon;
    CGImageRef   _flashIcon;
    CGFloat      _scale;
    BOOL         _lastDark;
    BOOL         _active;
    SBLayoutType _layoutType;
    BOOL         _flashing;
    uint64_t     _flashToken;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        self.layer.contentsGravity = kCAGravityCenter;
        _scale = 2.0;
        _lastDark = NO;
        _layoutType = SBLayout2Cols;
        [self rebuildIconsForce:YES];
    }
    return self;
}

- (void)dealloc {
    if (_idleIcon)    CGImageRelease(_idleIcon);
    if (_active2Icon) CGImageRelease(_active2Icon);
    if (_active3Icon) CGImageRelease(_active3Icon);
    if (_active4Icon) CGImageRelease(_active4Icon);
    if (_flashIcon)   CGImageRelease(_flashIcon);
}

- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self rebuildIconsForce:NO];
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    CGFloat s = self.window.backingScaleFactor;
    if (s >= 1.0 && fabs(s - _scale) > 0.01) {
        _scale = s;
        [self rebuildIconsForce:YES];
    }
}

- (CGImageRef)renderIconDark:(BOOL)isDark
                       panes:(int)panes
                      accent:(BOOL)accent
                       flash:(BOOL)flash {
    CGFloat w = 22.0;
    CGFloat h = 22.0;
    size_t pxW = (size_t)ceil(w * _scale);
    size_t pxH = (size_t)ceil(h * _scale);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, pxW, pxH, 8, pxW * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextScaleCTM(ctx, _scale, _scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGFloat mono = isDark ? 1.0 : 0.0;
    CGFloat baseAlpha = isDark ? 0.94 : 0.86;

    if (flash) {
        CGContextSetRGBStrokeColor(ctx, 0.19, isDark ? 0.82 : 0.70, 0.35, 1.0);
        CGContextSetRGBFillColor(ctx,   0.19, isDark ? 0.82 : 0.70, 0.35, 1.0);
    } else if (accent) {
        CGContextSetRGBStrokeColor(ctx, 0.04, 0.52, 1.0, 1.0);
        CGContextSetRGBFillColor(ctx,   0.04, 0.52, 1.0, 1.0);
    } else {
        CGContextSetRGBStrokeColor(ctx, mono, mono, mono, baseAlpha);
        CGContextSetRGBFillColor(ctx,   mono, mono, mono, baseAlpha);
    }

    // Outer rounded window frame (15 x 12 pt centered in 22x22)
    CGRect box = CGRectMake(3.5, 5.0, 15.0, 12.0);
    CGPathRef bp = CGPathCreateWithRoundedRect(box, 2.6, 2.6, NULL);
    CGContextSetLineWidth(ctx, 1.35);
    CGContextAddPath(ctx, bp);
    CGContextStrokePath(ctx);
    CGPathRelease(bp);

    CGContextSetLineCap(ctx, kCGLineCapRound);

    if (panes == 4) {
        // 2x2 grid lines inside window frame
        CGContextSetLineWidth(ctx, 1.25);
        CGContextMoveToPoint(ctx, 11.0, 5.5);
        CGContextAddLineToPoint(ctx, 11.0, 16.5);
        CGContextMoveToPoint(ctx, 4.0, 11.0);
        CGContextAddLineToPoint(ctx, 18.0, 11.0);
        CGContextStrokePath(ctx);
    } else if (panes == 3) {
        // Main left + 2 stacked right lines
        CGContextSetLineWidth(ctx, 1.25);
        CGContextMoveToPoint(ctx, 11.0, 5.5);
        CGContextAddLineToPoint(ctx, 11.0, 16.5);
        CGContextMoveToPoint(ctx, 11.0, 11.0);
        CGContextAddLineToPoint(ctx, 18.0, 11.0);
        CGContextStrokePath(ctx);
    } else {
        // Classic Chrome Split View center divider with subtle grab grip pill
        CGContextSetLineWidth(ctx, 1.25);
        CGContextMoveToPoint(ctx, 11.0, 5.6);
        CGContextAddLineToPoint(ctx, 11.0, 16.4);
        CGContextStrokePath(ctx);

        // Tiny grip pill right on the divider center
        CGRect pill = CGRectMake(9.9, 8.8, 2.2, 4.4);
        CGPathRef pp = CGPathCreateWithRoundedRect(pill, 1.0, 1.0, NULL);
        CGContextAddPath(ctx, pp);
        CGContextFillPath(ctx);
        CGPathRelease(pp);
    }

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}

- (void)applyActiveLayerContents {
    CGImageRef img = _idleIcon;
    if (_flashing) {
        img = _flashIcon;
    } else if (_active) {
        int n = sb_layout_pane_count(_layoutType);
        if (n == 4)      img = _active4Icon;
        else if (n == 3) img = _active3Icon;
        else             img = _active2Icon;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contentsScale = _scale;
    self.layer.contents = (__bridge id)img;
    [CATransaction commit];
}

- (void)rebuildIconsForce:(BOOL)force {
    NSAppearance *app = self.effectiveAppearance ?: [NSAppearance currentDrawingAppearance];
    NSAppearanceName best = [app bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL isDark = [best isEqualToString:NSAppearanceNameDarkAqua];
    if (!force && isDark == _lastDark && _idleIcon != NULL) return;
    _lastDark = isDark;

    CGFloat s = self.window.backingScaleFactor;
    if (s >= 1.0) _scale = s;

    CGImageRef i0 = [self renderIconDark:isDark panes:2 accent:NO  flash:NO];
    CGImageRef i2 = [self renderIconDark:isDark panes:2 accent:YES flash:NO];
    CGImageRef i3 = [self renderIconDark:isDark panes:3 accent:YES flash:NO];
    CGImageRef i4 = [self renderIconDark:isDark panes:4 accent:YES flash:NO];
    CGImageRef fl = [self renderIconDark:isDark panes:2 accent:NO  flash:YES];

    if (_idleIcon)    CGImageRelease(_idleIcon);
    if (_active2Icon) CGImageRelease(_active2Icon);
    if (_active3Icon) CGImageRelease(_active3Icon);
    if (_active4Icon) CGImageRelease(_active4Icon);
    if (_flashIcon)   CGImageRelease(_flashIcon);

    _idleIcon    = i0;
    _active2Icon = i2;
    _active3Icon = i3;
    _active4Icon = i4;
    _flashIcon   = fl;

    [self applyActiveLayerContents];
}

- (void)setActiveSplit:(BOOL)active layoutType:(SBLayoutType)layoutType {
    if (_active == active && _layoutType == layoutType) return;
    _active = active;
    _layoutType = layoutType;
    [self applyActiveLayerContents];
}

- (void)flashApplied {
    if ([NSWorkspace sharedWorkspace].accessibilityDisplayShouldReduceMotion) return;
    _flashing = YES;
    uint64_t tok = ++_flashToken;
    [self applyActiveLayerContents];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(420 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_flashToken != tok) return;
        s->_flashing = NO;
        [s applyActiveLayerContents];
    });
}

@end
