#import "SBDividerOverlay.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#include <malloc/malloc.h>
#include <math.h>
#include <time.h>

static double sb_monotonic_now(void) {
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9;
}

// -----------------------------------------------------------------------------
// Zero-Metal CPU Badge Renderer (for floating drag ratio pill & outline labels)
// -----------------------------------------------------------------------------

static CGImageRef sb_render_pill_image(NSString *text,
                                       CGFloat width,
                                       CGFloat height,
                                       CGFloat scale,
                                       BOOL accentGreen,
                                       BOOL darkPill) {
    size_t pxW = (size_t)ceil(width * scale);
    size_t pxH = (size_t)ceil(height * scale);
    if (pxW == 0 || pxH == 0) return NULL;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, pxW, pxH, 8, pxW * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextScaleCTM(ctx, scale, scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGRect r = CGRectInset(CGRectMake(0, 0, width, height), 0.75, 0.75);
    CGFloat rad = r.size.height * 0.5;
    CGPathRef p = CGPathCreateWithRoundedRect(r, rad, rad, NULL);

    if (accentGreen) {
        CGContextSetRGBFillColor(ctx, 0.14, 0.74, 0.34, 0.96);
    } else if (darkPill) {
        CGContextSetRGBFillColor(ctx, 0.08, 0.09, 0.12, 0.92);
    } else {
        CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.95);
    }
    CGContextAddPath(ctx, p);
    CGContextFillPath(ctx);

    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, accentGreen ? 0.35 : 0.24);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextAddPath(ctx, p);
    CGContextStrokePath(ctx);
    CGPathRelease(p);

    if (text.length > 0) {
        CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 11.5, NULL);
        CGColorRef white = CGColorCreateSRGB(1.0, 1.0, 1.0, 0.98);
        NSDictionary *attrs = @{
            (__bridge id)kCTFontAttributeName: (__bridge id)font,
            (__bridge id)kCTForegroundColorAttributeName: (__bridge id)white
        };
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
        CGFloat asc = 0, desc = 0, lead = 0;
        double tw = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
        CGFloat tx = round((width - (CGFloat)tw) * 0.5);
        CGFloat ty = round((height - (asc - desc)) * 0.5 - desc);
        CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
        CGContextSetTextPosition(ctx, tx, ty);
        CTLineDraw(line, ctx);
        CFRelease(line);
        CGColorRelease(white);
        CFRelease(font);
    }

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}

// -----------------------------------------------------------------------------
// Ephemeral Divider Strip Panel + View (Zero Metal, Zero drawRect:)
// -----------------------------------------------------------------------------

@interface SBDividerPanel : NSPanel
@end

@implementation SBDividerPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@class SBDividerStripView;

@protocol SBDividerStripViewDelegate <NSObject>
- (void)stripView:(SBDividerStripView *)view didBeginDrag:(NSEvent *)event;
- (void)stripView:(SBDividerStripView *)view didDrag:(NSEvent *)event;
- (void)stripView:(SBDividerStripView *)view didEndDrag:(NSEvent *)event;
- (void)stripViewDidDoubleClick:(SBDividerStripView *)view;
- (void)stripViewDidRightClick:(SBDividerStripView *)view;
@end

@interface SBDividerStripView : NSView
@property (nonatomic, weak) id<SBDividerStripViewDelegate> delegate;
@property (nonatomic, assign) int dividerIndex;
@property (nonatomic, assign) SBDividerAxis axis;
@property (nonatomic, assign) BOOL hovered;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) BOOL snapped;
- (void)renderContents;
@end

@implementation SBDividerStripView {
    NSTrackingArea *_trackingArea;
    BOOL            _cursorPushed;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        self.layer.contentsGravity = kCAGravityResize;
    }
    return self;
}

- (void)dealloc {
    [self popResizeCursorIfNeeded];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (BOOL)isOpaque { return NO; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) [self renderContents];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self renderContents];
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self renderContents];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                 options:(NSTrackingMouseEnteredAndExited |
                                                          NSTrackingMouseMoved |
                                                          NSTrackingActiveAlways |
                                                          NSTrackingInVisibleRect)
                                                   owner:self
                                                userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSCursor *)cursorForAxis {
    if (_axis == SBDividerVertical)   return [NSCursor resizeLeftRightCursor];
    if (_axis == SBDividerHorizontal) return [NSCursor resizeUpDownCursor];
    return [NSCursor crosshairCursor];
}

- (void)pushResizeCursorIfNeeded {
    if (!_cursorPushed) {
        [[self cursorForAxis] push];
        _cursorPushed = YES;
    }
}

- (void)popResizeCursorIfNeeded {
    if (_cursorPushed) {
        [NSCursor pop];
        _cursorPushed = NO;
    }
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    _hovered = YES;
    [self pushResizeCursorIfNeeded];
    [self renderContents];
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    _hovered = NO;
    if (!_dragging) {
        [self popResizeCursorIfNeeded];
    }
    [self renderContents];
}

- (void)mouseDown:(NSEvent *)event {
    if (event.clickCount == 2) {
        [self.delegate stripViewDidDoubleClick:self];
        return;
    }
    _dragging = YES;
    [self pushResizeCursorIfNeeded];
    [self renderContents];
    [self.delegate stripView:self didBeginDrag:event];
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_dragging) return;
    [self.delegate stripView:self didDrag:event];
}

- (void)mouseUp:(NSEvent *)event {
    if (!_dragging) return;
    _dragging = NO;
    _snapped = NO;
    if (!_hovered) {
        [self popResizeCursorIfNeeded];
    }
    [self renderContents];
    [self.delegate stripView:self didEndDrag:event];
}

- (void)rightMouseDown:(NSEvent *)event {
    (void)event;
    [self.delegate stripViewDidRightClick:self];
}

- (void)renderContents {
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w < 1.0 || h < 1.0) return;

    CGFloat scale = self.window.backingScaleFactor;
    if (scale < 1.0) scale = 2.0;

    size_t pxW = (size_t)ceil(w * scale);
    size_t pxH = (size_t)ceil(h * scale);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, pxW, pxH, 8, pxW * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return;

    CGContextScaleCTM(ctx, scale, scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    NSAppearance *app = self.effectiveAppearance ?: [NSAppearance currentDrawingAppearance];
    NSAppearanceName best = [app bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL isDark = [best isEqualToString:NSAppearanceNameDarkAqua];

    BOOL active = (_hovered || _dragging);

    if (_axis == SBDividerCross) {
        CGPoint c = CGPointMake(w * 0.5, h * 0.5);
        CGFloat r = active ? 8.0 : 5.5;
        if (_dragging && _snapped) {
            CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.96);
        } else if (active) {
            CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.95);
        } else {
            CGContextSetRGBFillColor(ctx, isDark ? 0.90 : 0.12, isDark ? 0.93 : 0.14, isDark ? 0.98 : 0.20, isDark ? 0.42 : 0.36);
        }
        CGContextAddArc(ctx, c.x, c.y, r, 0, 2.0 * M_PI, 0);
        CGContextFillPath(ctx);

        CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, active ? 0.85 : 0.40);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextAddArc(ctx, c.x, c.y, r - 0.6, 0, 2.0 * M_PI, 0);
        CGContextStrokePath(ctx);

        // Crisp mini cross glyph inside active circle
        if (active) {
            CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.95);
            CGContextSetLineWidth(ctx, 1.3);
            CGContextSetLineCap(ctx, kCGLineCapRound);
            CGContextMoveToPoint(ctx, c.x - 3.2, c.y);
            CGContextAddLineToPoint(ctx, c.x + 3.2, c.y);
            CGContextMoveToPoint(ctx, c.x, c.y - 3.2);
            CGContextAddLineToPoint(ctx, c.x, c.y + 3.2);
            CGContextStrokePath(ctx);
        }
    } else if (_axis == SBDividerVertical) {
        CGFloat cx = w * 0.5;
        // Full-height subtle accent hairline when hovered or dragging
        if (active) {
            if (_dragging && _snapped) {
                CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.82);
            } else {
                CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, _dragging ? 0.85 : 0.52);
            }
            CGFloat lw = _dragging ? 2.5 : 2.0;
            CGContextFillRect(ctx, CGRectMake(cx - lw * 0.5, 4.0, lw, MAX(0.0, h - 8.0)));
        }

        // Chrome Split View centered grip capsule pill
        CGFloat pillW = active ? 5.0 : 3.8;
        CGFloat pillH = active ? MIN(54.0, h * 0.55) : MIN(36.0, h * 0.45);
        CGRect pill = CGRectMake(cx - pillW * 0.5, (h - pillH) * 0.5, pillW, pillH);
        CGPathRef pp = CGPathCreateWithRoundedRect(pill, pillW * 0.5, pillW * 0.5, NULL);

        if (_dragging && _snapped) {
            CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.98);
        } else if (active) {
            CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.96);
        } else {
            CGContextSetRGBFillColor(ctx, isDark ? 0.88 : 0.16, isDark ? 0.91 : 0.18, isDark ? 0.96 : 0.24, isDark ? 0.45 : 0.36);
        }
        CGContextAddPath(ctx, pp);
        CGContextFillPath(ctx);

        CGContextSetRGBStrokeColor(ctx, isDark ? 1.0 : 0.0, isDark ? 1.0 : 0.0, isDark ? 1.0 : 0.0, active ? 0.35 : 0.18);
        CGContextSetLineWidth(ctx, 0.75);
        CGContextAddPath(ctx, pp);
        CGContextStrokePath(ctx);
        CGPathRelease(pp);
    } else {
        // Horizontal divider
        CGFloat cy = h * 0.5;
        if (active) {
            if (_dragging && _snapped) {
                CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.82);
            } else {
                CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, _dragging ? 0.85 : 0.52);
            }
            CGFloat lh = _dragging ? 2.5 : 2.0;
            CGContextFillRect(ctx, CGRectMake(4.0, cy - lh * 0.5, MAX(0.0, w - 8.0), lh));
        }

        CGFloat pillH = active ? 5.0 : 3.8;
        CGFloat pillW = active ? MIN(54.0, w * 0.55) : MIN(36.0, w * 0.45);
        CGRect pill = CGRectMake((w - pillW) * 0.5, cy - pillH * 0.5, pillW, pillH);
        CGPathRef pp = CGPathCreateWithRoundedRect(pill, pillH * 0.5, pillH * 0.5, NULL);

        if (_dragging && _snapped) {
            CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.98);
        } else if (active) {
            CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.96);
        } else {
            CGContextSetRGBFillColor(ctx, isDark ? 0.88 : 0.16, isDark ? 0.91 : 0.18, isDark ? 0.96 : 0.24, isDark ? 0.45 : 0.36);
        }
        CGContextAddPath(ctx, pp);
        CGContextFillPath(ctx);

        CGContextSetRGBStrokeColor(ctx, isDark ? 1.0 : 0.0, isDark ? 1.0 : 0.0, isDark ? 1.0 : 0.0, active ? 0.35 : 0.18);
        CGContextSetLineWidth(ctx, 0.75);
        CGContextAddPath(ctx, pp);
        CGContextStrokePath(ctx);
        CGPathRelease(pp);
    }

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!img) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contentsScale = scale;
    self.layer.contents = (__bridge id)img;
    [CATransaction commit];
    CGImageRelease(img);
}

@end

// -----------------------------------------------------------------------------
// SBDividerOverlayController
// -----------------------------------------------------------------------------

@interface SBDividerOverlayController () <SBDividerStripViewDelegate>
@end

@implementation SBDividerOverlayController {
    NSMutableArray<SBDividerPanel *> *_panels;
    SBDividerPanel                   *_badgePanel;
    NSView                           *_badgeView;

    // Ultra-lightweight CALayer-only outline preview (zero full-screen bitmap!)
    SBDividerPanel                   *_outlinePanel;
    CALayer                          *_outlinePaneLayers[kSBMaxPanes];
    CALayer                          *_outlineLabelLayers[kSBMaxPanes];

    double                            _primaryHeight;
    double                            _lastLiveDispatchTime;
    int                               _activeDragIndex;
    BOOL                              _visible;
    BOOL                              _dragging;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _panels = [NSMutableArray arrayWithCapacity:kSBMaxDividers];
        _activeDragIndex = -1;
        _primaryHeight = 900.0;
    }
    return self;
}

- (void)dealloc {
    [self hideAndRelease];
}

- (BOOL)isVisible { return _visible; }
- (BOOL)isDragging { return _dragging; }

- (SBDividerPanel *)createStripPanelWithFrame:(NSRect)frame {
    SBDividerPanel *p = [[SBDividerPanel alloc] initWithContentRect:frame
                                                          styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                            backing:NSBackingStoreBuffered
                                                              defer:NO];
    p.level = NSFloatingWindowLevel;
    p.collectionBehavior = (NSWindowCollectionBehaviorMoveToActiveSpace |
                            NSWindowCollectionBehaviorTransient |
                            NSWindowCollectionBehaviorFullScreenAuxiliary);
    p.hidesOnDeactivate = NO;
    p.opaque = NO;
    p.backgroundColor = [NSColor clearColor];
    p.hasShadow = NO;
    p.acceptsMouseMovedEvents = YES;
    p.releasedWhenClosed = NO;

    SBDividerStripView *v = [[SBDividerStripView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    v.autoresizingMask = (NSViewWidthSizable | NSViewHeightSizable);
    v.delegate = self;
    p.contentView = v;
    return p;
}

- (void)updateWithDividers:(const SBDividerSpec *)dividers
                     count:(int)count
      primaryDisplayHeight:(double)primaryHeight
                   visible:(BOOL)visible {
    _primaryHeight = primaryHeight;
    _visible = visible;

    if (!dividers || count <= 0) {
        [self hideAndRelease];
        return;
    }
    if (count > kSBMaxDividers) count = kSBMaxDividers;

    // Trim excess panels
    while ((int)_panels.count > count) {
        SBDividerPanel *extra = _panels.lastObject;
        [extra orderOut:nil];
        extra.contentView = nil;
        [extra close];
        [_panels removeLastObject];
    }

    for (int i = 0; i < count; i++) {
        SBRect cocoa = sb_ax_to_cocoa_rect(dividers[i].hitRect, primaryHeight);
        NSRect nsFrame = NSMakeRect(cocoa.x, cocoa.y, cocoa.w, cocoa.h);

        SBDividerPanel *panel = nil;
        if (i < (int)_panels.count) {
            panel = _panels[(NSUInteger)i];
            [panel setFrame:nsFrame display:NO];
        } else {
            panel = [self createStripPanelWithFrame:nsFrame];
            [_panels addObject:panel];
        }

        SBDividerStripView *view = (SBDividerStripView *)panel.contentView;
        view.dividerIndex = i;
        view.axis = dividers[i].axis;
        view.frame = NSMakeRect(0, 0, nsFrame.size.width, nsFrame.size.height);
        [view renderContents];

        if (visible) {
            [panel orderFrontRegardless];
        } else {
            [panel orderOut:nil];
        }
    }
}

- (void)setVisible:(BOOL)visible {
    _visible = visible;
    for (SBDividerPanel *p in _panels) {
        if (visible) {
            [p orderFrontRegardless];
        } else {
            [p orderOut:nil];
        }
    }
    if (!visible) {
        [self endDragFeedback];
    }
}

- (void)updateDragFeedbackWithPanes:(const SBRect *)panes
                          paneCount:(int)paneCount
                         paneLabels:(NSArray<NSString *> *)paneLabels
                          container:(SBRect)containerAX
               primaryDisplayHeight:(double)primaryHeight
                          badgeText:(NSString *)badgeText
                          pointerAX:(CGPoint)pointerAX
                            snapped:(BOOL)snapped {
    _primaryHeight = primaryHeight;

    // Update snapped highlight on active strip
    if (_activeDragIndex >= 0 && _activeDragIndex < (int)_panels.count) {
        SBDividerStripView *v = (SBDividerStripView *)_panels[(NSUInteger)_activeDragIndex].contentView;
        if (v.snapped != snapped) {
            v.snapped = snapped;
            [v renderContents];
        }
    }

    // 1. Floating Ratio Pill Badge beside pointer
    if (badgeText.length > 0) {
        CGFloat bw = MAX(80.0, (CGFloat)badgeText.length * 7.4 + 20.0);
        CGFloat bh = 24.0;
        // Position slightly above & right of pointer in Cocoa coordinates
        CGFloat cocoaPtrY = primaryHeight - pointerAX.y;
        CGFloat bx = pointerAX.x + 16.0;
        CGFloat by = cocoaPtrY + 14.0;

        SBRect contCocoa = sb_ax_to_cocoa_rect(containerAX, primaryHeight);
        if (bx + bw > contCocoa.x + contCocoa.w - 8.0) bx = pointerAX.x - bw - 16.0;
        if (by + bh > contCocoa.y + contCocoa.h - 8.0) by = cocoaPtrY - bh - 16.0;
        if (bx < contCocoa.x + 8.0) bx = contCocoa.x + 8.0;
        if (by < contCocoa.y + 8.0) by = contCocoa.y + 8.0;

        NSRect badgeFrame = NSMakeRect(round(bx), round(by), round(bw), bh);
        if (!_badgePanel) {
            _badgePanel = [[SBDividerPanel alloc] initWithContentRect:badgeFrame
                                                            styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                              backing:NSBackingStoreBuffered
                                                                defer:NO];
            _badgePanel.level = NSFloatingWindowLevel + 2;
            _badgePanel.ignoresMouseEvents = YES;
            _badgePanel.opaque = NO;
            _badgePanel.backgroundColor = [NSColor clearColor];
            _badgePanel.hasShadow = YES;
            _badgePanel.releasedWhenClosed = NO;

            _badgeView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, badgeFrame.size.width, badgeFrame.size.height)];
            _badgeView.wantsLayer = YES;
            _badgePanel.contentView = _badgeView;
        } else {
            [_badgePanel setFrame:badgeFrame display:NO];
            _badgeView.frame = NSMakeRect(0, 0, badgeFrame.size.width, badgeFrame.size.height);
        }

        CGFloat scale = _badgePanel.backingScaleFactor;
        if (scale < 1.0) scale = 2.0;
        CGImageRef img = sb_render_pill_image(badgeText, badgeFrame.size.width, badgeFrame.size.height, scale, snapped, NO);
        if (img) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _badgeView.layer.contentsScale = scale;
            _badgeView.layer.contents = (__bridge id)img;
            [CATransaction commit];
            CGImageRelease(img);
        }
        [_badgePanel orderFrontRegardless];
    }

    // 2. Ultra-Lightweight CALayer Outline Preview (only in Outline Preview mode)
    if (_resizeMode == SBResizeModeOutline && panes && paneCount > 0) {
        SBRect contCocoa = sb_ax_to_cocoa_rect(containerAX, primaryHeight);
        NSRect oFrame = NSMakeRect(contCocoa.x, contCocoa.y, contCocoa.w, contCocoa.h);

        if (!_outlinePanel) {
            _outlinePanel = [[SBDividerPanel alloc] initWithContentRect:oFrame
                                                              styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                                backing:NSBackingStoreBuffered
                                                                  defer:NO];
            _outlinePanel.level = NSFloatingWindowLevel + 1;
            _outlinePanel.ignoresMouseEvents = YES;
            _outlinePanel.opaque = NO;
            _outlinePanel.backgroundColor = [NSColor clearColor];
            _outlinePanel.hasShadow = NO;
            _outlinePanel.releasedWhenClosed = NO;

            NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, oFrame.size.width, oFrame.size.height)];
            root.wantsLayer = YES;
            _outlinePanel.contentView = root;

            CGColorRef fillCG = CGColorCreateSRGB(0.04, 0.52, 1.0, 0.13);
            CGColorRef strokeCG = CGColorCreateSRGB(0.04, 0.52, 1.0, 0.85);
            for (int i = 0; i < kSBMaxPanes; i++) {
                CALayer *box = [CALayer layer];
                box.backgroundColor = fillCG;
                box.borderColor = strokeCG;
                box.borderWidth = 2.0;
                box.cornerRadius = 10.0;
                box.hidden = YES;
                [root.layer addSublayer:box];
                _outlinePaneLayers[i] = box;

                CALayer *lbl = [CALayer layer];
                lbl.contentsGravity = kCAGravityCenter;
                [box addSublayer:lbl];
                _outlineLabelLayers[i] = lbl;
            }
            CGColorRelease(fillCG);
            CGColorRelease(strokeCG);
        } else {
            [_outlinePanel setFrame:oFrame display:NO];
        }

        CGFloat scale = _outlinePanel.backingScaleFactor;
        if (scale < 1.0) scale = 2.0;

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (int i = 0; i < kSBMaxPanes; i++) {
            if (i < paneCount) {
                SBRect pc = sb_ax_to_cocoa_rect(panes[i], primaryHeight);
                CGRect local = CGRectMake(pc.x - contCocoa.x, pc.y - contCocoa.y, pc.w, pc.h);
                _outlinePaneLayers[i].frame = local;
                _outlinePaneLayers[i].hidden = NO;

                NSString *lblText = (i < (int)paneLabels.count) ? paneLabels[(NSUInteger)i]
                                                                : [NSString stringWithFormat:@"Pane %d", i + 1];
                CGFloat lw = MIN(MAX(100.0, (CGFloat)lblText.length * 7.2 + 24.0), MAX(60.0, local.size.width - 16.0));
                CGFloat lh = 26.0;
                _outlineLabelLayers[i].frame = CGRectMake(round((local.size.width - lw) * 0.5),
                                                          round((local.size.height - lh) * 0.5),
                                                          lw, lh);
                CGImageRef li = sb_render_pill_image(lblText, lw, lh, scale, NO, YES);
                if (li) {
                    _outlineLabelLayers[i].contentsScale = scale;
                    _outlineLabelLayers[i].contents = (__bridge id)li;
                    CGImageRelease(li);
                }
            } else {
                _outlinePaneLayers[i].hidden = YES;
            }
        }
        [CATransaction commit];
        [_outlinePanel orderFrontRegardless];
    }
}

- (void)endDragFeedback {
    BOOL releasedAny = NO;
    if (_badgePanel) {
        [_badgePanel orderOut:nil];
        _badgePanel.contentView = nil;
        [_badgePanel close];
        _badgePanel = nil;
        _badgeView = nil;
        releasedAny = YES;
    }
    if (_outlinePanel) {
        [_outlinePanel orderOut:nil];
        _outlinePanel.contentView = nil;
        [_outlinePanel close];
        _outlinePanel = nil;
        for (int i = 0; i < kSBMaxPanes; i++) {
            _outlinePaneLayers[i] = nil;
            _outlineLabelLayers[i] = nil;
        }
        releasedAny = YES;
    }
    if (releasedAny) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            malloc_zone_pressure_relief(NULL, 0);
        });
    }
}

- (void)hideAndRelease {
    [self endDragFeedback];
    BOOL hadPanels = (_panels.count > 0);
    for (SBDividerPanel *p in _panels) {
        [p orderOut:nil];
        p.contentView = nil;
        [p close];
    }
    [_panels removeAllObjects];
    _visible = NO;
    _dragging = NO;
    _activeDragIndex = -1;
    if (hadPanels) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            malloc_zone_pressure_relief(NULL, 0);
        });
    }
}

// -----------------------------------------------------------------------------
// SBDividerStripViewDelegate
// -----------------------------------------------------------------------------

- (void)dispatchDragEvent:(NSEvent *)event forView:(SBDividerStripView *)view isFinal:(BOOL)isFinal {
    NSPoint mouse = [NSEvent mouseLocation];
    double axX = mouse.x;
    double axY = _primaryHeight - mouse.y;
    BOOL altHeld = ((event.modifierFlags & NSEventModifierFlagOption) != 0);
    BOOL shiftHeld = ((event.modifierFlags & NSEventModifierFlagShift) != 0);

    [self.delegate dividerOverlayDidDragIndex:view.dividerIndex
                                     pointerX:axX
                                     pointerY:axY
                                      altHeld:altHeld
                                    shiftHeld:shiftHeld
                                      isFinal:isFinal];
}

- (void)stripView:(SBDividerStripView *)view didBeginDrag:(NSEvent *)event {
    _dragging = YES;
    _activeDragIndex = view.dividerIndex;
    _lastLiveDispatchTime = 0.0;
    [self dispatchDragEvent:event forView:view isFinal:NO];
}

- (void)stripView:(SBDividerStripView *)view didDrag:(NSEvent *)event {
    double now = sb_monotonic_now();
    // Live Resize throttles AX calls to ~35 Hz (28 ms); Outline Preview updates at ~60 Hz (16 ms)
    double interval = (_resizeMode == SBResizeModeOutline) ? 0.016 : 0.028;
    if (now - _lastLiveDispatchTime < interval) return;
    _lastLiveDispatchTime = now;
    [self dispatchDragEvent:event forView:view isFinal:NO];
}

- (void)stripView:(SBDividerStripView *)view didEndDrag:(NSEvent *)event {
    _dragging = NO;
    [self dispatchDragEvent:event forView:view isFinal:YES];
    _activeDragIndex = -1;
    [self endDragFeedback];
}

- (void)stripViewDidDoubleClick:(SBDividerStripView *)view {
    [self.delegate dividerOverlayDidDoubleClickIndex:view.dividerIndex];
}

- (void)stripViewDidRightClick:(SBDividerStripView *)view {
    [self.delegate dividerOverlayDidRightClickSwapIndex:view.dividerIndex];
}

@end
