#import "SBPopover.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

@implementation SBKeyPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static const CGFloat kSBPopW           = 364.0;
static const CGFloat kSBPopHBase       = 472.0;

static double sb_pop_monotonic_now(void) {
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9;
}

enum {
    kSBHitNone = 0,
    // Header
    kSBHitUndo,
    kSBHitEqualize,
    kSBHitSettings,
    // Accessibility banner
    kSBHitAccessBanner,
    // Main controls
    kSBHitPaneTab0,
    kSBHitPaneTab1,
    kSBHitPaneTab2,
    kSBHitLayoutCard0,
    kSBHitLayoutCard1,
    kSBHitLayoutCard2,
    kSBHitLayoutCard3,
    kSBHitMiniDivider0,
    kSBHitMiniDivider1,
    kSBHitMiniDivider2,
    kSBHitMiniDivider3,
    kSBHitQuickPreset0,
    kSBHitQuickPreset1,
    kSBHitQuickPreset2,
    kSBHitQuickPreset3,
    kSBHitSavePreset,
    kSBHitSlotRow0,
    kSBHitSlotRow1,
    kSBHitSlotRow2,
    kSBHitSlotRow3,
    kSBHitSlotSwap0,
    kSBHitSlotSwap1,
    kSBHitSlotSwap2,
    kSBHitSlotSwap3,
    kSBHitApply,
    kSBHitFooterRelease,
    // Saved Custom Presets directly on Main Menu
    kSBHitSavedApplyBase = 120, // + 0..5
    kSBHitSavedDelBase   = 130, // + 0..5
    // Inline window picker overlay
    kSBHitPickerBackdrop = 200,
    kSBHitPickerRowBase  = 210, // + 0..8
    // Settings hits
    kSBHitSetDone = 300,
    kSBHitSetResizeLive,
    kSBHitSetResizeOutline,
    kSBHitSetDivShow,
    kSBHitSetDivOff,
    kSBHitSetGap0,
    kSBHitSetGap1,
    kSBHitSetGap2,
    kSBHitSetGap3,
    kSBHitSetPad0,
    kSBHitSetPad1,
    kSBHitSetPad2,
    kSBHitSetSnapOn,
    kSBHitSetSnapOff,
    kSBHitSetAccess          = 350,
    kSBHitSetLogin,
    kSBHitSetQuit,
    kSBHitSetUpdate
};

static const int kGapChoices[4] = { 0, 4, 8, 12 };
static const int kPadChoices[3] = { 0, 4, 8 };

typedef struct {
    NSRect headerUndo;
    NSRect headerEqualize;
    NSRect headerSettings;
    NSRect accessBanner;
    NSRect paneTabs[3];
    NSRect layoutCards[4];
    int    layoutCardCount;
    SBLayoutType layoutCardTypes[4];
    NSRect previewBox;
    NSRect previewInner;
    NSRect quickPresets[4];
    int    quickPresetCount;
    NSRect savePresetBtn;
    // Saved Custom Presets on Main Menu
    CGFloat savedHeaderY;
    NSRect  savedPresets[6];
    NSRect  savedPresetDels[6];
    int     savedPresetCount;
    NSRect slotRows[4];
    NSRect slotSwaps[4];
    int    slotCount;
    NSRect applyBtn;
    NSRect footerReleaseBtn;
    // Inline picker
    NSRect pickerCard;
    NSRect pickerRows[9];
    int    pickerRowCount;
    // Settings
    NSRect setDone;
    NSRect setResizeLive;
    NSRect setResizeOutline;
    NSRect setDivShow;
    NSRect setDivOff;
    NSRect setGaps[4];
    NSRect setPads[3];
    NSRect setSnapOn;
    NSRect setSnapOff;
    NSRect setAccess;
    NSRect setLogin;
    NSRect setQuit;
    NSRect setUpdate;
} SBPopoverGeo;

@implementation SBPopoverView {
    SBPopoverState               _state;
    NSArray<SBWindowInfo *>     *_windows;
    NSArray                     *_assignedSlots; // 4 elements: SBWindowInfo or NSNull
    const SBCustomPresetStore   *_presets;

    BOOL                         _settingsMode;
    int                          _pickingSlot;    // -1 when closed, 0..3 when picking
    int                          _hoveredHit;
    int                          _dragMiniDivIdx; // -1 when not dragging
    BOOL                         _miniSnapped;
    double                       _lastDragNotify;
    BOOL                         _savedFlash;
    NSTrackingArea              *_trackingArea;

    // Ephemeral tiny 16x16 app icon cache (CGImageRef), cleared immediately on dealloc
    NSMutableDictionary<NSNumber *, id> *_iconCache;
}

+ (CGFloat)popoverWidth { return kSBPopW; }

+ (CGFloat)popoverHeightForBanner:(BOOL)showBanner savedCount:(size_t)savedCount {
    CGFloat h = kSBPopHBase;
    if (showBanner) h += 26.0;
    size_t capped = (savedCount > 6) ? 6 : savedCount;
    if (capped > 0) {
        size_t rows = (capped + 1) / 2;
        h += 18.0 + (CGFloat)rows * 24.0 + 4.0;
    }
    return h;
}

- (instancetype)initWithFrame:(NSRect)frame
                        state:(const SBPopoverState *)state
                      windows:(NSArray<SBWindowInfo *> *)windows
                assignedSlots:(NSArray *)assignedSlots
                      presets:(const SBCustomPresetStore *)presets {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        if (state) _state = *state;
        _windows = windows ?: @[];
        _assignedSlots = assignedSlots ?: @[];
        _presets = presets;
        _pickingSlot = -1;
        _dragMiniDivIdx = -1;
        _iconCache = [NSMutableDictionary dictionaryWithCapacity:12];
    }
    return self;
}

- (void)dealloc {
    [_iconCache removeAllObjects];
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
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
                                                 options:(NSTrackingMouseMoved |
                                                          NSTrackingMouseEnteredAndExited |
                                                          NSTrackingActiveAlways)
                                                   owner:self
                                                userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)reloadWithState:(const SBPopoverState *)state
                windows:(NSArray<SBWindowInfo *> *)windows
          assignedSlots:(NSArray *)assignedSlots
                presets:(const SBCustomPresetStore *)presets {
    if (state) _state = *state;
    if (windows) _windows = windows;
    if (assignedSlots) _assignedSlots = assignedSlots;
    if (presets) _presets = presets;
    [self renderContents];
}

// -----------------------------------------------------------------------------
// Geometry Computation (Zero Overlap Top-Down Layout)
// -----------------------------------------------------------------------------

- (void)computeGeometry:(SBPopoverGeo *)outGeo {
    SBPopoverGeo *g = outGeo;
    memset(g, 0, sizeof(*g));
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;

    // Header buttons (top bar: y = H - 36 .. H - 10)
    CGFloat btnY = H - 35.0;
    g->headerUndo     = NSMakeRect(W - 116.0, btnY, 26.0, 26.0);
    g->headerEqualize = NSMakeRect(W - 86.0,  btnY + 2.0, 44.0, 22.0);
    g->headerSettings = NSMakeRect(W - 38.0,  btnY, 26.0, 26.0);

    CGFloat y = H - 44.0; // Below header divider

    if (!_state.accessibilityTrusted || _state.statusBanner[0] != '\0') {
        y -= 26.0;
        g->accessBanner = NSMakeRect(12.0, y, W - 24.0, 22.0);
        y -= 6.0;
    } else {
        y -= 6.0;
    }

    // Row 1: Pane Count Segmented Control (2 / 3 / 4 Windows)
    y -= 24.0;
    CGFloat segW = (W - 24.0 - 8.0) / 3.0;
    for (int i = 0; i < 3; i++) {
        g->paneTabs[i] = NSMakeRect(12.0 + i * (segW + 4.0), y, segW, 24.0);
    }
    y -= 8.0;

    // Row 2: Visual Layout Cards
    int paneCount = sb_layout_pane_count(_state.config.type);
    g->layoutCardCount = sb_layouts_for_pane_count(paneCount, g->layoutCardTypes);
    y -= 44.0;
    CGFloat cardGap = 6.0;
    CGFloat cardW = (W - 24.0 - cardGap * (CGFloat)(g->layoutCardCount - 1)) / (CGFloat)g->layoutCardCount;
    for (int i = 0; i < g->layoutCardCount; i++) {
        g->layoutCards[i] = NSMakeRect(12.0 + i * (cardW + cardGap), y, cardW, 44.0);
    }
    y -= 8.0;

    // Row 3: Interactive Draggable Mini-Preview
    y -= 104.0;
    g->previewBox   = NSMakeRect(12.0, y, W - 24.0, 104.0);
    g->previewInner = NSInsetRect(g->previewBox, 6.0, 6.0);
    y -= 7.0;

    // Row 4: Quick Ratio Chips + Save Preset
    SBQuickPreset qp[4];
    g->quickPresetCount = sb_layout_quick_presets(_state.config.type, qp);
    y -= 22.0;
    CGFloat saveW = 54.0;
    CGFloat chipsAvail = (W - 24.0) - saveW - 6.0;
    CGFloat chipGap = 4.0;
    CGFloat chipW = (g->quickPresetCount > 0)
        ? (chipsAvail - chipGap * (CGFloat)(g->quickPresetCount - 1)) / (CGFloat)g->quickPresetCount
        : chipsAvail;
    for (int i = 0; i < g->quickPresetCount; i++) {
        g->quickPresets[i] = NSMakeRect(12.0 + i * (chipW + chipGap), y, chipW, 22.0);
    }
    g->savePresetBtn = NSMakeRect(W - 12.0 - saveW, y, saveW, 22.0);

    // Row 4b: Saved Custom Presets right on the Main Menu (with per-preset Delete button)
    int sc = _presets ? (int)MIN(_presets->count, (size_t)6) : 0;
    g->savedPresetCount = sc;
    if (sc > 0) {
        y -= 18.0;
        g->savedHeaderY = y + 3.0;
        int rows = (sc + 1) / 2;
        for (int i = 0; i < sc; i++) {
            int r = i / 2;
            int col = i % 2;
            CGFloat px = 12.0 + col * 174.0;
            CGFloat py = y - (CGFloat)(r + 1) * 24.0;
            g->savedPresets[i]    = NSMakeRect(px, py + 2.0, 144.0, 21.0);
            g->savedPresetDels[i] = NSMakeRect(px + 146.0, py + 2.0, 20.0, 21.0);
        }
        y -= (CGFloat)rows * 24.0 + 4.0;
    }
    y -= 10.0;

    // Row 5: Window Slot Assigner (1..N)
    y -= 14.0; // section title
    g->slotCount = paneCount;
    for (int i = 0; i < paneCount; i++) {
        y -= 28.0;
        g->slotRows[i]  = NSMakeRect(12.0, y + 2.0, W - 24.0, 25.0);
        g->slotSwaps[i] = NSMakeRect(W - 38.0, y + 4.0, 22.0, 21.0);
    }

    // Row 6: Primary Bottom Bar
    if (_state.splitActive) {
        g->applyBtn         = NSMakeRect(12.0, 28.0, W - 114.0, 28.0);
        g->footerReleaseBtn = NSMakeRect(W - 96.0, 28.0, 84.0, 28.0);
    } else {
        g->applyBtn         = NSMakeRect(12.0, 28.0, W - 24.0, 28.0);
        g->footerReleaseBtn = NSZeroRect;
    }

    // Inline Window Picker Card (when a slot is clicked)
    if (_pickingSlot >= 0) {
        int rows = (int)MIN(_windows.count, (NSUInteger)8) + 1; // +1 for "Empty Slot"
        g->pickerRowCount = rows;
        CGFloat cardH = 30.0 + (CGFloat)rows * 26.0 + 8.0;
        CGFloat cardY = MAX(68.0, (H - cardH) * 0.5);
        g->pickerCard = NSMakeRect(18.0, cardY, W - 36.0, cardH);
        for (int i = 0; i < rows; i++) {
            g->pickerRows[i] = NSMakeRect(24.0, cardY + cardH - 30.0 - (CGFloat)(i + 1) * 26.0, W - 48.0, 24.0);
        }
    }

    // Settings Mode Geometry (cleanly spaced, Saved Presets live on Main Menu)
    g->setDone = NSMakeRect(W - 64.0, H - 35.0, 52.0, 24.0);
    CGFloat sy = H - 64.0;
    // Resize Mode
    sy -= 24.0;
    g->setResizeLive    = NSMakeRect(12.0, sy, 166.0, 24.0);
    g->setResizeOutline = NSMakeRect(186.0, sy, 166.0, 24.0);
    sy -= 26.0;
    // Floating Dividers
    sy -= 24.0;
    g->setDivShow = NSMakeRect(12.0, sy, 166.0, 24.0);
    g->setDivOff  = NSMakeRect(186.0, sy, 166.0, 24.0);
    sy -= 26.0;
    // Inner Gap (4 options)
    sy -= 24.0;
    for (int i = 0; i < 4; i++) {
        g->setGaps[i] = NSMakeRect(12.0 + i * 86.5, sy, 80.5, 24.0);
    }
    sy -= 26.0;
    // Outer Padding (3 options)
    sy -= 24.0;
    for (int i = 0; i < 3; i++) {
        g->setPads[i] = NSMakeRect(12.0 + i * 115.3, sy, 109.3, 24.0);
    }
    sy -= 26.0;
    // Magnetic Snap
    sy -= 24.0;
    g->setSnapOn  = NSMakeRect(12.0, sy, 166.0, 24.0);
    g->setSnapOff = NSMakeRect(186.0, sy, 166.0, 24.0);

    // Fixed bottom settings rows (anchored cleanly from bottom)
    g->setAccess = NSMakeRect(12.0, 104.0, W - 24.0, 26.0);
    g->setLogin  = NSMakeRect(12.0, 72.0, W - 24.0, 26.0);
    g->setQuit   = NSMakeRect(12.0, 36.0, 128.0, 26.0);
    g->setUpdate = NSMakeRect(W - 156.0, 36.0, 144.0, 26.0);
}

- (void)computeMiniPreviewGeometry:(const SBPopoverGeo *)geo
                          outPanes:(SBRect[kSBMaxPanes])outPanes
                       outDividers:(SBDividerSpec[kSBMaxDividers])outDivs
                       outDivCount:(int *)outDivCount {
    SBRect cont = { 0.0, 0.0, geo->previewInner.size.width, geo->previewInner.size.height };
    SBLayoutConfig miniCfg = _state.config;
    miniCfg.innerGap = 6;
    miniCfg.outerPadding = 0;
    SBSize miniMins[kSBMaxPanes] = { {46.0, 26.0}, {46.0, 26.0}, {46.0, 26.0}, {46.0, 26.0} };
    sb_layout_compute(&miniCfg, cont, miniMins, outPanes, outDivs, outDivCount);
}

- (NSRect)miniRectToViewRect:(SBRect)r insideInner:(NSRect)inner {
    return NSMakeRect(inner.origin.x + r.x,
                      inner.origin.y + (inner.size.height - (r.y + r.h)),
                      r.w,
                      r.h);
}

// -----------------------------------------------------------------------------
// Hit Testing
// -----------------------------------------------------------------------------

- (int)hitTestPoint:(NSPoint)pt {
    SBPopoverGeo g;
    [self computeGeometry:&g];

    if (_settingsMode) {
        if (NSPointInRect(pt, g.setDone))          return kSBHitSetDone;
        if (NSPointInRect(pt, g.setResizeLive))    return kSBHitSetResizeLive;
        if (NSPointInRect(pt, g.setResizeOutline)) return kSBHitSetResizeOutline;
        if (NSPointInRect(pt, g.setDivShow))       return kSBHitSetDivShow;
        if (NSPointInRect(pt, g.setDivOff))        return kSBHitSetDivOff;
        for (int i = 0; i < 4; i++) if (NSPointInRect(pt, g.setGaps[i])) return kSBHitSetGap0 + i;
        for (int i = 0; i < 3; i++) if (NSPointInRect(pt, g.setPads[i])) return kSBHitSetPad0 + i;
        if (NSPointInRect(pt, g.setSnapOn))        return kSBHitSetSnapOn;
        if (NSPointInRect(pt, g.setSnapOff))       return kSBHitSetSnapOff;
        if (NSPointInRect(pt, g.setAccess))        return kSBHitSetAccess;
        if (NSPointInRect(pt, g.setLogin))         return kSBHitSetLogin;
        if (NSPointInRect(pt, g.setQuit))          return kSBHitSetQuit;
        if (NSPointInRect(pt, g.setUpdate))        return kSBHitSetUpdate;
        return kSBHitNone;
    }

    if (_pickingSlot >= 0) {
        for (int i = 0; i < g.pickerRowCount; i++) {
            if (NSPointInRect(pt, g.pickerRows[i])) return kSBHitPickerRowBase + i;
        }
        return kSBHitPickerBackdrop;
    }

    if (NSPointInRect(pt, g.headerUndo))     return kSBHitUndo;
    if (NSPointInRect(pt, g.headerEqualize)) return kSBHitEqualize;
    if (NSPointInRect(pt, g.headerSettings)) return kSBHitSettings;
    if ((!_state.accessibilityTrusted || _state.statusBanner[0] != '\0') &&
        NSPointInRect(pt, g.accessBanner)) return kSBHitAccessBanner;

    for (int i = 0; i < 3; i++) if (NSPointInRect(pt, g.paneTabs[i])) return kSBHitPaneTab0 + i;
    for (int i = 0; i < g.layoutCardCount; i++) if (NSPointInRect(pt, g.layoutCards[i])) return kSBHitLayoutCard0 + i;

    if (NSPointInRect(pt, g.previewBox)) {
        SBRect panes[kSBMaxPanes];
        SBDividerSpec divs[kSBMaxDividers];
        int divCount = 0;
        [self computeMiniPreviewGeometry:&g outPanes:panes outDividers:divs outDivCount:&divCount];
        // Check in reverse order so Cross handle (last) wins over vertical/horizontal lines
        for (int i = divCount - 1; i >= 0; i--) {
            NSRect hr = [self miniRectToViewRect:divs[i].hitRect insideInner:g.previewInner];
            if (NSPointInRect(pt, hr)) return kSBHitMiniDivider0 + i;
        }
    }

    for (int i = 0; i < g.quickPresetCount; i++) {
        if (NSPointInRect(pt, g.quickPresets[i])) return kSBHitQuickPreset0 + i;
    }
    if (NSPointInRect(pt, g.savePresetBtn)) return kSBHitSavePreset;

    for (int i = 0; i < g.savedPresetCount; i++) {
        if (NSPointInRect(pt, g.savedPresetDels[i])) return kSBHitSavedDelBase + i;
        if (NSPointInRect(pt, g.savedPresets[i]))    return kSBHitSavedApplyBase + i;
    }

    for (int i = 0; i < g.slotCount; i++) {
        if (NSPointInRect(pt, g.slotSwaps[i])) return kSBHitSlotSwap0 + i;
        if (NSPointInRect(pt, g.slotRows[i]))  return kSBHitSlotRow0 + i;
    }

    if (NSPointInRect(pt, g.applyBtn)) return kSBHitApply;
    if (_state.splitActive && NSPointInRect(pt, g.footerReleaseBtn)) return kSBHitFooterRelease;

    return kSBHitNone;
}

// -----------------------------------------------------------------------------
// Mouse & Keyboard Handling
// -----------------------------------------------------------------------------

- (void)updateCursorForHit:(int)hit {
    if (hit >= kSBHitMiniDivider0 && hit <= kSBHitMiniDivider3) {
        SBPopoverGeo g;
        [self computeGeometry:&g];
        SBRect panes[kSBMaxPanes];
        SBDividerSpec divs[kSBMaxDividers];
        int divCount = 0;
        [self computeMiniPreviewGeometry:&g outPanes:panes outDividers:divs outDivCount:&divCount];
        int idx = hit - kSBHitMiniDivider0;
        if (idx >= 0 && idx < divCount) {
            if (divs[idx].axis == SBDividerVertical)        [[NSCursor resizeLeftRightCursor] set];
            else if (divs[idx].axis == SBDividerHorizontal) [[NSCursor resizeUpDownCursor] set];
            else                                            [[NSCursor crosshairCursor] set];
            return;
        }
    }
    [[NSCursor arrowCursor] set];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    int hit = [self hitTestPoint:pt];
    [self updateCursorForHit:hit];
    if (hit != _hoveredHit) {
        _hoveredHit = hit;
        [self renderContents];
    }
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    [[NSCursor arrowCursor] set];
    if (_hoveredHit != kSBHitNone) {
        _hoveredHit = kSBHitNone;
        [self renderContents];
    }
}

- (void)handleMiniDragAtPoint:(NSPoint)pt event:(NSEvent *)event isFinal:(BOOL)isFinal {
    if (_dragMiniDivIdx < 0) return;
    SBPopoverGeo g;
    [self computeGeometry:&g];
    SBRect cont = { 0.0, 0.0, g.previewInner.size.width, g.previewInner.size.height };
    double mx = pt.x - g.previewInner.origin.x;
    double my = g.previewInner.size.height - (pt.y - g.previewInner.origin.y);

    SBLayoutConfig miniCfg = _state.config;
    miniCfg.innerGap = 6;
    miniCfg.outerPadding = 0;
    SBSize miniMins[kSBMaxPanes] = { {46.0, 26.0}, {46.0, 26.0}, {46.0, 26.0}, {46.0, 26.0} };

    bool altHeld = (event.modifierFlags & NSEventModifierFlagOption) != 0;
    bool shiftHeld = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    bool snapped = false;
    bool changed = sb_layout_drag_divider(&miniCfg, _dragMiniDivIdx, cont, mx, my,
                                          altHeld, shiftHeld, _state.magneticSnap,
                                          miniMins, &snapped);
    _miniSnapped = snapped;
    if (changed) {
        _state.config.ratios[0] = miniCfg.ratios[0];
        _state.config.ratios[1] = miniCfg.ratios[1];
        _state.config.ratios[2] = miniCfg.ratios[2];
        _state.config.gridLinked = miniCfg.gridLinked;
        [self renderContents];
    }

    double now = sb_pop_monotonic_now();
    if (isFinal || (changed && now - _lastDragNotify >= 0.030)) {
        _lastDragNotify = now;
        [self.delegate popoverDidUpdateConfig:_state.config isFinal:isFinal];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    int hit = [self hitTestPoint:pt];
    SBPopoverGeo g;
    [self computeGeometry:&g];

    if (hit >= kSBHitMiniDivider0 && hit <= kSBHitMiniDivider3) {
        if (event.clickCount == 2) {
            [self.delegate popoverDidEqualize];
            return;
        }
        _dragMiniDivIdx = hit - kSBHitMiniDivider0;
        _lastDragNotify = 0.0;
        [self handleMiniDragAtPoint:pt event:event isFinal:NO];
        return;
    }

    if (_settingsMode) {
        if (hit == kSBHitSetDone) {
            _settingsMode = NO;
            [self renderContents];
        } else if (hit == kSBHitSetResizeLive) {
            [self.delegate popoverDidSetResizeMode:SBResizeModeLive];
        } else if (hit == kSBHitSetResizeOutline) {
            [self.delegate popoverDidSetResizeMode:SBResizeModeOutline];
        } else if (hit == kSBHitSetDivShow) {
            [self.delegate popoverDidSetShowDividers:YES];
        } else if (hit == kSBHitSetDivOff) {
            [self.delegate popoverDidSetShowDividers:NO];
        } else if (hit >= kSBHitSetGap0 && hit <= kSBHitSetGap3) {
            [self.delegate popoverDidSetInnerGap:kGapChoices[hit - kSBHitSetGap0]];
        } else if (hit >= kSBHitSetPad0 && hit <= kSBHitSetPad2) {
            [self.delegate popoverDidSetOuterPadding:kPadChoices[hit - kSBHitSetPad0]];
        } else if (hit == kSBHitSetSnapOn) {
            [self.delegate popoverDidSetMagneticSnap:YES];
        } else if (hit == kSBHitSetSnapOff) {
            [self.delegate popoverDidSetMagneticSnap:NO];
        } else if (hit == kSBHitSetAccess) {
            [self.delegate popoverDidRequestAccessibilityPrompt];
        } else if (hit == kSBHitSetLogin) {
            [self.delegate popoverDidToggleLaunchAtLogin];
        } else if (hit == kSBHitSetQuit) {
            [self.delegate popoverDidRequestQuit];
        } else if (hit == kSBHitSetUpdate) {
            [self.delegate popoverDidRequestUpdateAction];
        }
        return;
    }

    if (_pickingSlot >= 0) {
        if (hit >= kSBHitPickerRowBase && hit < kSBHitPickerRowBase + g.pickerRowCount) {
            int row = hit - kSBHitPickerRowBase;
            int slot = _pickingSlot;
            _pickingSlot = -1;
            if (row < (int)MIN(_windows.count, (NSUInteger)8)) {
                [self.delegate popoverDidAssignWindow:_windows[(NSUInteger)row] toSlot:slot];
            } else {
                [self.delegate popoverDidAssignWindow:nil toSlot:slot];
            }
        } else {
            _pickingSlot = -1;
            [self renderContents];
        }
        return;
    }

    switch (hit) {
        case kSBHitUndo:
            if (_state.canUndo) [self.delegate popoverDidUndo];
            break;
        case kSBHitEqualize:
            [self.delegate popoverDidEqualize];
            break;
        case kSBHitFooterRelease:
            if (_state.splitActive) [self.delegate popoverDidReleaseSplit];
            break;
        case kSBHitSettings:
            _settingsMode = YES;
            _hoveredHit = kSBHitNone;
            [self renderContents];
            break;
        case kSBHitAccessBanner:
            [self.delegate popoverDidRequestAccessibilityPrompt];
            break;
        case kSBHitPaneTab0:
            [self.delegate popoverDidSelectLayoutType:sb_layout_default_for_pane_count(2)];
            break;
        case kSBHitPaneTab1:
            [self.delegate popoverDidSelectLayoutType:sb_layout_default_for_pane_count(3)];
            break;
        case kSBHitPaneTab2:
            [self.delegate popoverDidSelectLayoutType:sb_layout_default_for_pane_count(4)];
            break;
        case kSBHitSavePreset:
            _savedFlash = YES;
            [self.delegate popoverDidSaveCustomPreset];
            [self renderContents];
            {
                __weak typeof(self) weakSelf = self;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)),
                               dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) s = weakSelf;
                    if (!s) return;
                    s->_savedFlash = NO;
                    [s renderContents];
                });
            }
            break;
        case kSBHitApply:
            [self.delegate popoverDidApplySplit];
            break;
        default:
            if (hit >= kSBHitLayoutCard0 && hit <= kSBHitLayoutCard3) {
                int idx = hit - kSBHitLayoutCard0;
                if (idx < g.layoutCardCount) {
                    [self.delegate popoverDidSelectLayoutType:g.layoutCardTypes[idx]];
                }
            } else if (hit >= kSBHitQuickPreset0 && hit <= kSBHitQuickPreset3) {
                int idx = hit - kSBHitQuickPreset0;
                SBQuickPreset qp[4];
                int n = sb_layout_quick_presets(_state.config.type, qp);
                if (idx < n) {
                    _state.config.ratios[0] = qp[idx].ratios[0];
                    _state.config.ratios[1] = qp[idx].ratios[1];
                    _state.config.ratios[2] = qp[idx].ratios[2];
                    if (_state.config.type == SBLayout4Grid) {
                        _state.config.gridLinked = qp[idx].gridLinked;
                    }
                    [self.delegate popoverDidUpdateConfig:_state.config isFinal:YES];
                }
            } else if (hit >= kSBHitSavedApplyBase && hit < kSBHitSavedApplyBase + 6) {
                int idx = hit - kSBHitSavedApplyBase;
                if (_presets && (size_t)idx < _presets->count) {
                    [self.delegate popoverDidApplyCustomPresetId:_presets->items[idx].id];
                }
            } else if (hit >= kSBHitSavedDelBase && hit < kSBHitSavedDelBase + 6) {
                int idx = hit - kSBHitSavedDelBase;
                if (_presets && (size_t)idx < _presets->count) {
                    [self.delegate popoverDidDeleteCustomPresetId:_presets->items[idx].id];
                }
            } else if (hit >= kSBHitSlotSwap0 && hit <= kSBHitSlotSwap3) {
                int sA = hit - kSBHitSlotSwap0;
                int sB = (sA + 1) % g.slotCount;
                [self.delegate popoverDidSwapSlot:sA withSlot:sB];
            } else if (hit >= kSBHitSlotRow0 && hit <= kSBHitSlotRow3) {
                _pickingSlot = hit - kSBHitSlotRow0;
                _hoveredHit = kSBHitNone;
                [self renderContents];
            }
            break;
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (_dragMiniDivIdx < 0) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    [self handleMiniDragAtPoint:pt event:event isFinal:NO];
}

- (void)mouseUp:(NSEvent *)event {
    if (_dragMiniDivIdx < 0) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    [self handleMiniDragAtPoint:pt event:event isFinal:YES];
    _dragMiniDivIdx = -1;
    _miniSnapped = NO;
    [self renderContents];
}

- (void)keyDown:(NSEvent *)event {
    NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    unsigned short kc = event.keyCode;
    NSString *chars = event.charactersIgnoringModifiers;

    if (kc == 53) { // Escape
        if (_pickingSlot >= 0) {
            _pickingSlot = -1;
            [self renderContents];
        } else if (_settingsMode) {
            _settingsMode = NO;
            [self renderContents];
        } else {
            [self.delegate popoverDidRequestClose];
        }
        return;
    }

    if ((mods & NSEventModifierFlagCommand) && [chars isEqualToString:@","]) {
        _settingsMode = !_settingsMode;
        _pickingSlot = -1;
        [self renderContents];
        return;
    }

    if ((mods & NSEventModifierFlagCommand) && [chars isEqualToString:@"q"]) {
        [self.delegate popoverDidRequestQuit];
        return;
    }

    if (_settingsMode || _pickingSlot >= 0) return;

    if (kc == 36 || kc == 76) { // Return / Enter
        [self.delegate popoverDidApplySplit];
        return;
    }
    if ([chars isEqualToString:@"2"]) {
        [self.delegate popoverDidSelectLayoutType:sb_layout_default_for_pane_count(2)];
    } else if ([chars isEqualToString:@"3"]) {
        [self.delegate popoverDidSelectLayoutType:sb_layout_default_for_pane_count(3)];
    } else if ([chars isEqualToString:@"4"]) {
        [self.delegate popoverDidSelectLayoutType:sb_layout_default_for_pane_count(4)];
    } else if ([chars isEqualToString:@"="]) {
        [self.delegate popoverDidEqualize];
    } else if ((mods & NSEventModifierFlagCommand) && [chars isEqualToString:@"z"]) {
        if (_state.canUndo) [self.delegate popoverDidUndo];
    }
}

// -----------------------------------------------------------------------------
// Ephemeral 16x16 App Icon Cache (Zero Idle RAM!)
// -----------------------------------------------------------------------------

- (CGImageRef)iconForPid:(pid_t)pid {
    if (pid <= 0) return NULL;
    NSNumber *key = @(pid);
    id cached = _iconCache[key];
    if (cached) {
        return (cached == [NSNull null]) ? NULL : (__bridge CGImageRef)cached;
    }
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSImage *nsImg = app.icon;
    if (!nsImg) {
        _iconCache[key] = [NSNull null];
        return NULL;
    }
    NSRect rect = NSMakeRect(0, 0, 32, 32);
    CGImageRef cg = [nsImg CGImageForProposedRect:&rect context:nil hints:nil];
    if (!cg) {
        _iconCache[key] = [NSNull null];
        return NULL;
    }

    // Rasterize cleanly to a tiny 32x32 bitmap so NSImage doesn't linger
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, 32, 32, 8, 32 * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 32, 32), cg);
    CGImageRef small = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (small) {
        _iconCache[key] = (__bridge_transfer id)small;
        return (__bridge CGImageRef)_iconCache[key];
    }
    return NULL;
}

// -----------------------------------------------------------------------------
// CoreGraphics + CoreText Drawing Helpers (Zero Metal, Zero TextKit)
// -----------------------------------------------------------------------------

- (void)fillRoundedRect:(NSRect)r radius:(CGFloat)rad inContext:(CGContextRef)ctx {
    CGPathRef p = CGPathCreateWithRoundedRect(NSRectToCGRect(r), rad, rad, NULL);
    CGContextAddPath(ctx, p);
    CGContextFillPath(ctx);
    CGPathRelease(p);
}

- (void)strokeRoundedRect:(NSRect)r radius:(CGFloat)rad width:(CGFloat)w inContext:(CGContextRef)ctx {
    CGPathRef p = CGPathCreateWithRoundedRect(NSRectToCGRect(r), rad, rad, NULL);
    CGContextSetLineWidth(ctx, w);
    CGContextAddPath(ctx, p);
    CGContextStrokePath(ctx);
    CGPathRelease(p);
}

- (void)drawText:(const char *)utf8
         atPoint:(NSPoint)pt
        maxWidth:(CGFloat)maxW
            font:(CTFontRef)font
           color:(CGColorRef)color
       inContext:(CGContextRef)ctx {
    if (!utf8 || !utf8[0] || maxW <= 4.0) return;
    NSString *str = [NSString stringWithUTF8String:utf8];
    if (!str.length) return;

    NSDictionary *attrs = @{
        (__bridge id)kCTFontAttributeName: (__bridge id)font,
        (__bridge id)kCTForegroundColorAttributeName: (__bridge id)color
    };
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:str attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
    double w = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    if (w > maxW) {
        NSAttributedString *ellAS = [[NSAttributedString alloc] initWithString:@"\xE2\x80\xA6" attributes:attrs];
        CTLineRef ell = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)ellAS);
        CTLineRef trunc = CTLineCreateTruncatedLine(line, maxW, kCTLineTruncationEnd, ell);
        CFRelease(ell);
        if (trunc) {
            CFRelease(line);
            line = trunc;
        }
    }
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    CGContextSetTextPosition(ctx, round(pt.x), round(pt.y));
    CTLineDraw(line, ctx);
    CFRelease(line);
}

- (void)drawCenteredText:(const char *)utf8
                  inRect:(NSRect)r
                    font:(CTFontRef)font
                   color:(CGColorRef)color
               inContext:(CGContextRef)ctx {
    if (!utf8 || !utf8[0]) return;
    NSString *str = [NSString stringWithUTF8String:utf8];
    if (!str.length) return;

    NSDictionary *attrs = @{
        (__bridge id)kCTFontAttributeName: (__bridge id)font,
        (__bridge id)kCTForegroundColorAttributeName: (__bridge id)color
    };
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:str attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
    CGFloat asc = 0, desc = 0, lead = 0;
    double tw = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
    if (tw > r.size.width - 6.0 && r.size.width > 12.0) {
        NSAttributedString *ellAS = [[NSAttributedString alloc] initWithString:@"\xE2\x80\xA6" attributes:attrs];
        CTLineRef ell = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)ellAS);
        CTLineRef trunc = CTLineCreateTruncatedLine(line, r.size.width - 6.0, kCTLineTruncationEnd, ell);
        CFRelease(ell);
        if (trunc) {
            CFRelease(line);
            line = trunc;
            tw = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
        }
    }
    CGFloat tx = round(r.origin.x + (r.size.width - (CGFloat)tw) * 0.5);
    CGFloat ty = round(r.origin.y + (r.size.height - (asc - desc)) * 0.5 - desc);
    CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
    CGContextSetTextPosition(ctx, tx, ty);
    CTLineDraw(line, ctx);
    CFRelease(line);
}

- (void)drawGearIcon:(CGContextRef)ctx center:(CGPoint)c color:(CGColorRef)color {
    CGContextSaveGState(ctx);
    CGContextSetStrokeColorWithColor(ctx, color);
    CGContextSetLineWidth(ctx, 1.3);
    CGContextAddArc(ctx, c.x, c.y, 4.1, 0, 2.0 * M_PI, 0);
    CGContextStrokePath(ctx);
    CGContextAddArc(ctx, c.x, c.y, 1.4, 0, 2.0 * M_PI, 0);
    CGContextStrokePath(ctx);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    for (int i = 0; i < 6; i++) {
        CGFloat a = (CGFloat)i * (CGFloat)(M_PI / 3.0);
        CGContextMoveToPoint(ctx, c.x + cos(a) * 4.7, c.y + sin(a) * 4.7);
        CGContextAddLineToPoint(ctx, c.x + cos(a) * 6.3, c.y + sin(a) * 6.3);
    }
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
}

- (void)drawLayoutGlyph:(SBLayoutType)type
                 inRect:(NSRect)box
                 active:(BOOL)active
                 isDark:(BOOL)isDark
              inContext:(CGContextRef)ctx {
    SBLayoutConfig tmp = sb_layout_default_config(type, 2, 0);
    // Compute in 4x virtual space so minimum pane rules never distort small 36x22 glyphs
    const double s = 4.0;
    SBRect cont = { 0.0, 0.0, box.size.width * s, box.size.height * s };
    tmp.innerGap = (int)llround(2.0 * s);
    SBSize mins[kSBMaxPanes] = { {12, 12}, {12, 12}, {12, 12}, {12, 12} };
    SBRect panes[kSBMaxPanes];
    int n = sb_layout_compute(&tmp, cont, mins, panes, NULL, NULL);
    for (int i = 0; i < n; i++) {
        SBRect scaled = { panes[i].x / s, panes[i].y / s, panes[i].w / s, panes[i].h / s };
        NSRect pr = [self miniRectToViewRect:scaled insideInner:box];
        if (active) {
            CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, (i == 0) ? 0.58 : 0.32);
            CGContextSetRGBStrokeColor(ctx, 0.25, 0.68, 1.0, 0.92);
        } else {
            CGFloat c = isDark ? 1.0 : 0.0;
            CGContextSetRGBFillColor(ctx, c, c, c, (i == 0) ? (isDark ? 0.26 : 0.18) : (isDark ? 0.13 : 0.09));
            CGContextSetRGBStrokeColor(ctx, c, c, c, isDark ? 0.38 : 0.26);
        }
        [self fillRoundedRect:pr radius:2.0 inContext:ctx];
        [self strokeRoundedRect:pr radius:2.0 width:0.8 inContext:ctx];
    }
}

typedef struct {
    BOOL       isDark;
    CTFontRef  ctTitle;
    CTFontRef  ctRow;
    CTFontRef  ctRowB;
    CTFontRef  ctSmall;
    CTFontRef  ctSmallB;
    CTFontRef  ctTiny;
    CGColorRef fg;
    CGColorRef secFG;
    CGColorRef mutedFG;
    CGColorRef whiteCG;
    CGColorRef blueCG;
    CGColorRef greenCG;
    CGColorRef amberCG;
    CGColorRef redCG;
} SBDrawTheme;

- (void)drawPillButton:(NSRect)r
                 title:(const char *)title
              selected:(BOOL)selected
               hovered:(BOOL)hovered
                  font:(CTFontRef)font
                 color:(CGColorRef)fgColor
                accent:(CGColorRef)accentColor
                 theme:(const SBDrawTheme *)t
             inContext:(CGContextRef)ctx {
    if (selected) {
        CGContextSetFillColorWithColor(ctx, accentColor);
        [self fillRoundedRect:r radius:6.0 inContext:ctx];
        [self drawCenteredText:title inRect:r font:font color:t->whiteCG inContext:ctx];
    } else {
        CGFloat c = t->isDark ? 1.0 : 0.0;
        CGContextSetRGBFillColor(ctx, c, c, c, hovered ? (t->isDark ? 0.16 : 0.11) : (t->isDark ? 0.08 : 0.055));
        [self fillRoundedRect:r radius:6.0 inContext:ctx];
        CGContextSetRGBStrokeColor(ctx, c, c, c, t->isDark ? 0.12 : 0.10);
        [self strokeRoundedRect:r radius:6.0 width:0.7 inContext:ctx];
        [self drawCenteredText:title inRect:r font:font color:fgColor inContext:ctx];
    }
}

// -----------------------------------------------------------------------------
// Main CPU Bitmap Render Pipeline
// -----------------------------------------------------------------------------

- (CGImageRef)renderSnapshotWithScale:(CGFloat)scale dark:(BOOL)isDark {
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    if (W < 10.0 || H < 10.0) return NULL;
    if (scale < 1.0) scale = 2.0;

    size_t pxW = (size_t)ceil(W * scale);
    size_t pxH = (size_t)ceil(H * scale);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, pxW, pxH, 8, pxW * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextScaleCTM(ctx, scale, scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    SBDrawTheme t;
    t.isDark   = isDark;
    t.ctTitle  = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, 13.5, NULL);
    t.ctRow    = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 11.5, NULL);
    t.ctRowB   = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, 11.5, NULL);
    t.ctSmall  = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 10.0, NULL);
    t.ctSmallB = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, 10.0, NULL);
    t.ctTiny   = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 9.2, NULL);
    t.fg       = CGColorCreateSRGB(isDark ? 0.95 : 0.10, isDark ? 0.96 : 0.11, isDark ? 0.98 : 0.14, 0.96);
    t.secFG    = CGColorCreateSRGB(isDark ? 0.72 : 0.34, isDark ? 0.75 : 0.37, isDark ? 0.80 : 0.42, 0.92);
    t.mutedFG  = CGColorCreateSRGB(isDark ? 0.52 : 0.48, isDark ? 0.55 : 0.51, isDark ? 0.62 : 0.56, 0.92);
    t.whiteCG  = CGColorCreateSRGB(1.0, 1.0, 1.0, 0.98);
    t.blueCG   = CGColorCreateSRGB(0.04, 0.52, 1.0, 1.0);
    t.greenCG  = CGColorCreateSRGB(0.19, isDark ? 0.82 : 0.68, 0.35, 1.0);
    t.amberCG  = CGColorCreateSRGB(1.0, isDark ? 0.62 : 0.50, 0.04, 1.0);
    t.redCG    = CGColorCreateSRGB(1.0, 0.27, 0.23, 1.0);

    // Outer card surface
    NSRect card = NSMakeRect(0.5, 0.5, W - 1.0, H - 1.0);
    if (isDark) {
        CGContextSetRGBFillColor(ctx, 0.105, 0.112, 0.135, 0.97);
    } else {
        CGContextSetRGBFillColor(ctx, 0.965, 0.968, 0.978, 0.98);
    }
    [self fillRoundedRect:card radius:12.0 inContext:ctx];

    CGContextSetRGBStrokeColor(ctx, isDark ? 1.0 : 0.0, isDark ? 1.0 : 0.0, isDark ? 1.0 : 0.0, isDark ? 0.15 : 0.14);
    [self strokeRoundedRect:card radius:12.0 width:1.0 inContext:ctx];

    SBPopoverGeo g;
    [self computeGeometry:&g];

    if (_settingsMode) {
        [self renderSettingsInContext:ctx geo:&g theme:&t];
    } else {
        [self renderMainInContext:ctx geo:&g theme:&t];
    }

    CGColorRelease(t.fg);
    CGColorRelease(t.secFG);
    CGColorRelease(t.mutedFG);
    CGColorRelease(t.whiteCG);
    CGColorRelease(t.blueCG);
    CGColorRelease(t.greenCG);
    CGColorRelease(t.amberCG);
    CGColorRelease(t.redCG);

    CFRelease(t.ctTitle);
    CFRelease(t.ctRow);
    CFRelease(t.ctRowB);
    CFRelease(t.ctSmall);
    CFRelease(t.ctSmallB);
    CFRelease(t.ctTiny);

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}

- (void)renderMainInContext:(CGContextRef)ctx
                        geo:(const SBPopoverGeo *)gp
                      theme:(const SBDrawTheme *)t {
    BOOL isDark = t->isDark;
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    CGFloat mono = isDark ? 1.0 : 0.0;

    // 1. Header Bar
    CGContextSetFillColorWithColor(ctx, _state.splitActive ? t->blueCG : t->mutedFG);
    CGContextAddArc(ctx, 20.0, H - 22.0, 3.8, 0, 2.0 * M_PI, 0);
    CGContextFillPath(ctx);

    [self drawText:"SplitBar" atPoint:NSMakePoint(30.0, H - 27.0) maxWidth:90.0 font:t->ctTitle color:t->fg inContext:ctx];

    char badge[48] = {0};
    if (_state.splitActive) {
        char sum[32];
        sb_layout_format_summary(&_state.config, sum, sizeof(sum));
        snprintf(badge, sizeof(badge), "Active \xC2\xB7 %s", sum);
    } else if (_state.displayLabel[0]) {
        strlcpy(badge, _state.displayLabel, sizeof(badge));
    } else {
        strlcpy(badge, "Ready", sizeof(badge));
    }
    NSRect badgeR = NSMakeRect(92.0, H - 30.5, 146.0, 17.0);
    CGContextSetRGBFillColor(ctx, _state.splitActive ? 0.04 : mono,
                             _state.splitActive ? 0.52 : mono,
                             _state.splitActive ? 1.0 : mono,
                             _state.splitActive ? 0.20 : (isDark ? 0.08 : 0.06));
    [self fillRoundedRect:badgeR radius:8.5 inContext:ctx];
    [self drawCenteredText:badge inRect:badgeR font:t->ctTiny color:(_state.splitActive ? t->blueCG : t->mutedFG) inContext:ctx];

    // Header actions: Undo (↩), Equal (clear labeled pill), Settings (⚙)
    {
        BOOL undoHov = (_hoveredHit == kSBHitUndo && _state.canUndo);
        if (undoHov) {
            CGContextSetRGBFillColor(ctx, mono, mono, mono, isDark ? 0.14 : 0.09);
            [self fillRoundedRect:gp->headerUndo radius:6.0 inContext:ctx];
        }
        CGContextSaveGState(ctx);
        if (!_state.canUndo) CGContextSetAlpha(ctx, 0.32);
        [self drawCenteredText:"\xE2\x86\xA9" inRect:gp->headerUndo font:t->ctRowB color:t->secFG inContext:ctx];
        CGContextRestoreGState(ctx);
    }
    [self drawPillButton:gp->headerEqualize title:"Equal" selected:NO
                 hovered:(_hoveredHit == kSBHitEqualize) font:t->ctTiny
                   color:t->secFG accent:t->blueCG theme:t inContext:ctx];
    {
        BOOL setHov = (_hoveredHit == kSBHitSettings);
        if (setHov) {
            CGContextSetRGBFillColor(ctx, mono, mono, mono, isDark ? 0.14 : 0.09);
            [self fillRoundedRect:gp->headerSettings radius:6.0 inContext:ctx];
        }
        [self drawGearIcon:ctx center:CGPointMake(NSMidX(gp->headerSettings), NSMidY(gp->headerSettings)) color:t->secFG];
    }

    CGContextSetRGBFillColor(ctx, mono, mono, mono, isDark ? 0.10 : 0.08);
    CGContextFillRect(ctx, CGRectMake(12.0, H - 44.0, W - 24.0, 0.75));

    // 2. Accessibility / Status Banner (when untrusted or last AX apply failed)
    if (!_state.accessibilityTrusted || _state.statusBanner[0] != '\0') {
        CGContextSetRGBFillColor(ctx, 1.0, 0.62, 0.04, (_hoveredHit == kSBHitAccessBanner) ? 0.28 : 0.18);
        [self fillRoundedRect:gp->accessBanner radius:6.0 inContext:ctx];
        const char *msg = _state.statusBanner[0] ? _state.statusBanner
                                                 : "Grant Accessibility to arrange windows \xE2\x86\x92";
        [self drawCenteredText:msg inRect:gp->accessBanner font:t->ctSmallB color:t->amberCG inContext:ctx];
    }

    // 3. Pane Count Tabs (2 / 3 / 4 Windows)
    int paneCount = sb_layout_pane_count(_state.config.type);
    const char *tabLabels[3] = { "2 Windows", "3 Windows", "4 Windows" };
    for (int i = 0; i < 3; i++) {
        [self drawPillButton:gp->paneTabs[i] title:tabLabels[i] selected:(paneCount == i + 2)
                     hovered:(_hoveredHit == kSBHitPaneTab0 + i) font:t->ctRowB
                       color:t->fg accent:t->blueCG theme:t inContext:ctx];
    }

    // 4. Visual Layout Cards
    for (int i = 0; i < gp->layoutCardCount; i++) {
        NSRect cr = gp->layoutCards[i];
        SBLayoutType lt = gp->layoutCardTypes[i];
        BOOL sel = (_state.config.type == lt);
        BOOL hov = (_hoveredHit == kSBHitLayoutCard0 + i);

        if (sel) {
            CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, isDark ? 0.18 : 0.12);
            [self fillRoundedRect:cr radius:8.0 inContext:ctx];
            CGContextSetRGBStrokeColor(ctx, 0.04, 0.52, 1.0, 0.90);
            [self strokeRoundedRect:cr radius:8.0 width:1.3 inContext:ctx];
        } else {
            CGContextSetRGBFillColor(ctx, mono, mono, mono, hov ? (isDark ? 0.12 : 0.08) : (isDark ? 0.06 : 0.04));
            [self fillRoundedRect:cr radius:8.0 inContext:ctx];
            CGContextSetRGBStrokeColor(ctx, mono, mono, mono, isDark ? 0.11 : 0.09);
            [self strokeRoundedRect:cr radius:8.0 width:0.75 inContext:ctx];
        }

        NSRect glyphR = NSMakeRect(cr.origin.x + (cr.size.width - 36.0) * 0.5, cr.origin.y + 16.0, 36.0, 22.0);
        [self drawLayoutGlyph:lt inRect:glyphR active:sel isDark:isDark inContext:ctx];
        [self drawCenteredText:sb_layout_short_name(lt)
                        inRect:NSMakeRect(cr.origin.x + 2.0, cr.origin.y + 2.0, cr.size.width - 4.0, 12.0)
                          font:t->ctTiny color:(sel ? t->blueCG : t->secFG) inContext:ctx];
    }

    // 5. Interactive Draggable Mini-Preview Canvas
    CGContextSetRGBFillColor(ctx, isDark ? 0.06 : 0.91, isDark ? 0.065 : 0.92, isDark ? 0.08 : 0.94, 1.0);
    [self fillRoundedRect:gp->previewBox radius:9.0 inContext:ctx];
    CGContextSetRGBStrokeColor(ctx, mono, mono, mono, isDark ? 0.14 : 0.12);
    [self strokeRoundedRect:gp->previewBox radius:9.0 width:0.8 inContext:ctx];

    SBRect mPanes[kSBMaxPanes];
    SBDividerSpec mDivs[kSBMaxDividers];
    int mDivCount = 0;
    [self computeMiniPreviewGeometry:gp outPanes:mPanes outDividers:mDivs outDivCount:&mDivCount];

    double totalH = gp->previewInner.size.height - 6.0;
    double totalPaneArea = 0.0;
    for (int i = 0; i < paneCount; i++) totalPaneArea += mPanes[i].w * mPanes[i].h;
    if (totalPaneArea < 1.0) totalPaneArea = 1.0;

    for (int i = 0; i < paneCount; i++) {
        NSRect pr = [self miniRectToViewRect:mPanes[i] insideInner:gp->previewInner];
        CGContextSetRGBFillColor(ctx, isDark ? 0.15 : 1.0, isDark ? 0.165 : 1.0, isDark ? 0.20 : 1.0, 0.96);
        [self fillRoundedRect:pr radius:5.0 inContext:ctx];
        CGContextSetRGBStrokeColor(ctx, mono, mono, mono, isDark ? 0.14 : 0.12);
        [self strokeRoundedRect:pr radius:5.0 width:0.75 inContext:ctx];

        NSRect numR = NSMakeRect(pr.origin.x + 5.0, NSMaxY(pr) - 18.0, 14.0, 14.0);
        CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.88);
        [self fillRoundedRect:numR radius:4.0 inContext:ctx];
        char numBuf[4];
        snprintf(numBuf, sizeof(numBuf), "%d", i + 1);
        [self drawCenteredText:numBuf inRect:numR font:t->ctTiny color:t->whiteCG inContext:ctx];

        SBWindowInfo *assigned = (i < (int)_assignedSlots.count && [_assignedSlots[(NSUInteger)i] isKindOfClass:[SBWindowInfo class]])
                                 ? _assignedSlots[(NSUInteger)i] : nil;
        const char *label = assigned ? assigned.appName.UTF8String : "Empty";
        if (pr.size.width >= 60.0) {
            [self drawText:label atPoint:NSMakePoint(pr.origin.x + 22.0, NSMaxY(pr) - 14.5)
                  maxWidth:pr.size.width - 26.0 font:t->ctSmallB color:(assigned ? t->fg : t->mutedFG) inContext:ctx];
        }

        int pct = 50;
        if (_state.config.type == SBLayout2Rows) {
            pct = (int)llround((mPanes[i].h / MAX(1.0, totalH)) * 100.0);
        } else if (_state.config.type == SBLayout2Cols || _state.config.type == SBLayout3Cols || _state.config.type == SBLayout4Cols) {
            double denom = gp->previewInner.size.width - 6.0 * (double)(paneCount - 1);
            pct = (int)llround((mPanes[i].w / MAX(1.0, denom)) * 100.0);
        } else {
            pct = (int)llround(((mPanes[i].w * mPanes[i].h) / totalPaneArea) * 100.0);
        }
        char pctBuf[12];
        snprintf(pctBuf, sizeof(pctBuf), "%d%%", pct);
        if (pr.size.height >= 36.0) {
            [self drawCenteredText:pctBuf
                            inRect:NSMakeRect(pr.origin.x + 2.0, pr.origin.y + 4.0, pr.size.width - 4.0, 14.0)
                              font:t->ctTiny color:t->mutedFG inContext:ctx];
        }
    }

    // Mini Chrome-Style Divider Handles inside preview
    for (int i = 0; i < mDivCount; i++) {
        BOOL active = (_dragMiniDivIdx == i || _hoveredHit == kSBHitMiniDivider0 + i);
        NSRect vr = [self miniRectToViewRect:mDivs[i].visualRect insideInner:gp->previewInner];
        if (mDivs[i].axis == SBDividerCross) {
            CGPoint c = CGPointMake(NSMidX(vr), NSMidY(vr));
            CGContextSetFillColorWithColor(ctx, (_dragMiniDivIdx == i && _miniSnapped) ? t->greenCG : (active ? t->blueCG : t->secFG));
            CGContextAddArc(ctx, c.x, c.y, active ? 5.0 : 3.8, 0, 2.0 * M_PI, 0);
            CGContextFillPath(ctx);
        } else if (mDivs[i].axis == SBDividerVertical) {
            CGFloat cx = NSMidX(vr);
            CGFloat ph = MIN(36.0, vr.size.height * 0.52);
            NSRect pill = NSMakeRect(cx - (active ? 2.1 : 1.5), NSMidY(vr) - ph * 0.5, active ? 4.2 : 3.0, ph);
            CGContextSetFillColorWithColor(ctx, (_dragMiniDivIdx == i && _miniSnapped) ? t->greenCG : t->blueCG);
            CGContextSaveGState(ctx);
            CGContextSetAlpha(ctx, active ? 1.0 : 0.80);
            [self fillRoundedRect:pill radius:2.0 inContext:ctx];
            CGContextRestoreGState(ctx);
        } else {
            CGFloat cy = NSMidY(vr);
            CGFloat pw = MIN(36.0, vr.size.width * 0.52);
            NSRect pill = NSMakeRect(NSMidX(vr) - pw * 0.5, cy - (active ? 2.1 : 1.5), pw, active ? 4.2 : 3.0);
            CGContextSetFillColorWithColor(ctx, (_dragMiniDivIdx == i && _miniSnapped) ? t->greenCG : t->blueCG);
            CGContextSaveGState(ctx);
            CGContextSetAlpha(ctx, active ? 1.0 : 0.80);
            [self fillRoundedRect:pill radius:2.0 inContext:ctx];
            CGContextRestoreGState(ctx);
        }
    }

    // 6. Quick Ratio Chips + Save Button
    SBQuickPreset qp[4];
    int qn = sb_layout_quick_presets(_state.config.type, qp);
    for (int i = 0; i < qn; i++) {
        BOOL match = (fabs(_state.config.ratios[0] - qp[i].ratios[0]) < 0.015 &&
                      (paneCount == 2 || fabs(_state.config.ratios[1] - qp[i].ratios[1]) < 0.015));
        [self drawPillButton:gp->quickPresets[i] title:qp[i].label selected:match
                     hovered:(_hoveredHit == kSBHitQuickPreset0 + i) font:t->ctTiny
                       color:t->secFG accent:t->blueCG theme:t inContext:ctx];
    }
    [self drawPillButton:gp->savePresetBtn title:(_savedFlash ? "Saved!" : "+ Save") selected:_savedFlash
                 hovered:(_hoveredHit == kSBHitSavePreset) font:t->ctTiny
                   color:t->blueCG accent:t->greenCG theme:t inContext:ctx];

    // 6b. Saved Custom Presets right on the Main Menu (each with click-to-apply + × delete)
    if (gp->savedPresetCount > 0 && _presets) {
        [self drawText:"SAVED PRESETS" atPoint:NSMakePoint(14.0, gp->savedHeaderY)
              maxWidth:140.0 font:t->ctTiny color:t->mutedFG inContext:ctx];
        [self drawText:"Click to apply \xC2\xB7 \xC3\x97 delete" atPoint:NSMakePoint(W - 138.0, gp->savedHeaderY)
              maxWidth:128.0 font:t->ctTiny color:t->mutedFG inContext:ctx];
        for (int i = 0; i < gp->savedPresetCount; i++) {
            const SBCustomPreset *cp = &_presets->items[i];
            BOOL isCurrent = (_state.config.type == cp->config.type &&
                              fabs(_state.config.ratios[0] - cp->config.ratios[0]) < 0.015 &&
                              fabs(_state.config.ratios[1] - cp->config.ratios[1]) < 0.015);
            [self drawPillButton:gp->savedPresets[i] title:cp->name selected:isCurrent
                         hovered:(_hoveredHit == kSBHitSavedApplyBase + i) font:t->ctTiny
                           color:t->fg accent:t->blueCG theme:t inContext:ctx];
            BOOL delHov = (_hoveredHit == kSBHitSavedDelBase + i);
            CGContextSetRGBFillColor(ctx, 1.0, 0.27, 0.23, delHov ? 0.32 : 0.14);
            [self fillRoundedRect:gp->savedPresetDels[i] radius:5.0 inContext:ctx];
            [self drawCenteredText:"\xC3\x97" inRect:gp->savedPresetDels[i] font:t->ctSmallB color:t->redCG inContext:ctx];
        }
    }

    // 7. Window Slot Assigner Header & Rows
    CGFloat slotHeaderY = (gp->slotCount > 0) ? (NSMaxY(gp->slotRows[0]) + 4.0) : 160.0;
    [self drawText:"WINDOW SLOTS" atPoint:NSMakePoint(14.0, slotHeaderY) maxWidth:140.0 font:t->ctTiny color:t->mutedFG inContext:ctx];
    [self drawText:"Click to pick \xC2\xB7 \xE2\x87\x84 swap" atPoint:NSMakePoint(W - 134.0, slotHeaderY) maxWidth:124.0 font:t->ctTiny color:t->mutedFG inContext:ctx];

    for (int i = 0; i < gp->slotCount; i++) {
        NSRect rr = gp->slotRows[i];
        BOOL hovRow  = (_hoveredHit == kSBHitSlotRow0 + i);
        BOOL hovSwap = (_hoveredHit == kSBHitSlotSwap0 + i);

        CGContextSetRGBFillColor(ctx, mono, mono, mono, (hovRow || hovSwap) ? (isDark ? 0.12 : 0.08) : (isDark ? 0.055 : 0.04));
        [self fillRoundedRect:rr radius:6.0 inContext:ctx];

        NSRect numR = NSMakeRect(rr.origin.x + 5.0, rr.origin.y + 4.5, 16.0, 16.0);
        CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.85);
        [self fillRoundedRect:numR radius:4.0 inContext:ctx];
        char nBuf[4];
        snprintf(nBuf, sizeof(nBuf), "%d", i + 1);
        [self drawCenteredText:nBuf inRect:numR font:t->ctTiny color:t->whiteCG inContext:ctx];

        SBWindowInfo *win = (i < (int)_assignedSlots.count && [_assignedSlots[(NSUInteger)i] isKindOfClass:[SBWindowInfo class]])
                            ? _assignedSlots[(NSUInteger)i] : nil;

        CGFloat textX = rr.origin.x + 26.0;
        if (win) {
            CGImageRef icon = [self iconForPid:win.pid];
            if (icon) {
                CGContextDrawImage(ctx, CGRectMake(rr.origin.x + 25.0, rr.origin.y + 4.5, 16.0, 16.0), icon);
                textX = rr.origin.x + 46.0;
            }
            char lineBuf[128];
            if (win.windowTitle.length > 0 && ![win.windowTitle isEqualToString:win.appName]) {
                snprintf(lineBuf, sizeof(lineBuf), "%s \xE2\x80\x94 %s", win.appName.UTF8String, win.windowTitle.UTF8String);
            } else {
                strlcpy(lineBuf, win.appName.UTF8String, sizeof(lineBuf));
            }
            [self drawText:lineBuf atPoint:NSMakePoint(textX, rr.origin.y + 8.0)
                  maxWidth:(gp->slotSwaps[i].origin.x - textX - 6.0) font:t->ctRow color:t->fg inContext:ctx];
        } else {
            [self drawText:"Empty slot (click to assign window)" atPoint:NSMakePoint(textX, rr.origin.y + 8.0)
                  maxWidth:(gp->slotSwaps[i].origin.x - textX - 6.0) font:t->ctSmall color:t->mutedFG inContext:ctx];
        }

        if (hovSwap) {
            CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, 0.25);
            [self fillRoundedRect:gp->slotSwaps[i] radius:4.5 inContext:ctx];
        }
        [self drawCenteredText:"\xE2\x87\x84" inRect:gp->slotSwaps[i] font:t->ctSmallB color:(hovSwap ? t->blueCG : t->secFG) inContext:ctx];
    }

    // 8. Bottom Primary Action Bar + Shortcut Legend
    CGContextSetRGBFillColor(ctx, mono, mono, mono, isDark ? 0.10 : 0.08);
    CGContextFillRect(ctx, CGRectMake(12.0, 62.0, W - 24.0, 0.75));

    CGContextSetRGBFillColor(ctx, 0.04, 0.52, 1.0, (_hoveredHit == kSBHitApply) ? 1.0 : 0.90);
    [self fillRoundedRect:gp->applyBtn radius:7.0 inContext:ctx];
    [self drawCenteredText:(_state.splitActive ? "Focus Split  \xE2\x86\xB5" : "Apply Split  \xE2\x86\xB5")
                    inRect:gp->applyBtn font:t->ctRowB color:t->whiteCG inContext:ctx];

    if (_state.splitActive) {
        CGContextSetRGBFillColor(ctx, 1.0, 0.27, 0.23, (_hoveredHit == kSBHitFooterRelease) ? 0.28 : 0.16);
        [self fillRoundedRect:gp->footerReleaseBtn radius:7.0 inContext:ctx];
        [self drawCenteredText:"Release" inRect:gp->footerReleaseBtn font:t->ctRowB color:t->redCG inContext:ctx];
    }

    const char *footerHint = "\xE2\x8C\x83\xE2\x8C\xA5" "Space open \xC2\xB7 \xE2\x8C\x83\xE2\x8C\xA5" "2/3/4 split \xC2\xB7 \xE2\x8C\x83\xE2\x8C\xA5\xE2\x86\x90\xE2\x86\x92 size \xC2\xB7 \xE2\x8C\x83\xE2\x8C\xA5" "Z undo";
    if (_hoveredHit == kSBHitUndo) {
        footerHint = _state.canUndo ? "Undo last split & restore window frames (\xE2\x8C\x83\xE2\x8C\xA5" "Z)"
                                    : "Undo last split (nothing to undo yet)";
    } else if (_hoveredHit == kSBHitEqualize) {
        footerHint = "Reset all panes to equal sizes (50/50, 33/33/33, 2\xC3\x97" "2 \xC2\xB7 \xE2\x8C\x83\xE2\x8C\xA5=)";
    } else if (_hoveredHit == kSBHitSettings) {
        footerHint = "Settings: gaps, resize mode, launch at login & quit (\xE2\x8C\x98,)";
    } else if (_hoveredHit == kSBHitSavePreset) {
        footerHint = "Save current layout & ratios to Saved Presets below";
    } else if (_hoveredHit >= kSBHitSavedApplyBase && _hoveredHit < kSBHitSavedApplyBase + 6) {
        footerHint = "Apply this saved custom layout & ratio preset";
    } else if (_hoveredHit >= kSBHitSavedDelBase && _hoveredHit < kSBHitSavedDelBase + 6) {
        footerHint = "Delete this saved preset";
    } else if (_hoveredHit >= kSBHitMiniDivider0 && _hoveredHit <= kSBHitMiniDivider3) {
        footerHint = "Drag divider to resize panes \xC2\xB7 Double-click to equalize";
    } else if (_hoveredHit >= kSBHitSlotSwap0 && _hoveredHit <= kSBHitSlotSwap3) {
        footerHint = "Swap this window with the next slot";
    } else if (_hoveredHit == kSBHitApply) {
        footerHint = _state.splitActive ? "Changes apply live \xC2\xB7 Click to bring split windows to front (\xE2\x86\xB5)"
                                        : "Arrange windows into this split & show dividers (\xE2\x86\xB5)";
    } else if (_hoveredHit == kSBHitFooterRelease) {
        footerHint = "Release active split & hide floating dividers (\xE2\x8C\x83\xE2\x8C\xA5\xE2\x8C\xAB)";
    }
    [self drawCenteredText:footerHint inRect:NSMakeRect(8.0, 6.0, W - 16.0, 16.0) font:t->ctTiny color:t->mutedFG inContext:ctx];

    // 9. Inline Zero-NSMenu Window Picker Overlay (when picking a slot)
    if (_pickingSlot >= 0) {
        CGContextSetRGBFillColor(ctx, 0.0, 0.0, 0.0, isDark ? 0.52 : 0.28);
        [self fillRoundedRect:NSMakeRect(1.0, 1.0, W - 2.0, H - 2.0) radius:12.0 inContext:ctx];

        CGContextSetRGBFillColor(ctx, isDark ? 0.14 : 0.98, isDark ? 0.15 : 0.985, isDark ? 0.18 : 0.995, 0.99);
        [self fillRoundedRect:gp->pickerCard radius:10.0 inContext:ctx];
        CGContextSetRGBStrokeColor(ctx, mono, mono, mono, isDark ? 0.22 : 0.18);
        [self strokeRoundedRect:gp->pickerCard radius:10.0 width:1.0 inContext:ctx];

        char pTitle[48];
        snprintf(pTitle, sizeof(pTitle), "Assign Window to Slot %d", _pickingSlot + 1);
        [self drawText:pTitle atPoint:NSMakePoint(gp->pickerCard.origin.x + 12.0, NSMaxY(gp->pickerCard) - 20.0)
              maxWidth:gp->pickerCard.size.width - 24.0 font:t->ctRowB color:t->fg inContext:ctx];

        SBWindowInfo *curWin = (_pickingSlot < (int)_assignedSlots.count && [_assignedSlots[(NSUInteger)_pickingSlot] isKindOfClass:[SBWindowInfo class]])
                               ? _assignedSlots[(NSUInteger)_pickingSlot] : nil;

        int winRows = (int)MIN(_windows.count, (NSUInteger)8);
        for (int i = 0; i < gp->pickerRowCount; i++) {
            NSRect rr = gp->pickerRows[i];
            BOOL hov = (_hoveredHit == kSBHitPickerRowBase + i);
            if (hov) {
                CGContextSetFillColorWithColor(ctx, t->blueCG);
                [self fillRoundedRect:rr radius:6.0 inContext:ctx];
            }
            if (i < winRows) {
                SBWindowInfo *w = _windows[(NSUInteger)i];
                BOOL isCurrent = (curWin && [curWin isSameWindowAs:w]);
                CGFloat tx = rr.origin.x + 8.0;
                CGImageRef ic = [self iconForPid:w.pid];
                if (ic) {
                    CGContextDrawImage(ctx, CGRectMake(rr.origin.x + 6.0, rr.origin.y + 4.0, 16.0, 16.0), ic);
                    tx = rr.origin.x + 26.0;
                }
                char lbl[128];
                if (w.windowTitle.length > 0 && ![w.windowTitle isEqualToString:w.appName]) {
                    snprintf(lbl, sizeof(lbl), "%s \xE2\x80\x94 %s", w.appName.UTF8String, w.windowTitle.UTF8String);
                } else {
                    strlcpy(lbl, w.appName.UTF8String, sizeof(lbl));
                }
                [self drawText:lbl atPoint:NSMakePoint(tx, rr.origin.y + 7.5)
                      maxWidth:(rr.size.width - (tx - rr.origin.x) - 22.0)
                          font:(isCurrent ? t->ctRowB : t->ctRow) color:(hov ? t->whiteCG : t->fg) inContext:ctx];
                if (isCurrent) {
                    [self drawText:"\xE2\x9C\x93" atPoint:NSMakePoint(NSMaxX(rr) - 16.0, rr.origin.y + 7.5)
                          maxWidth:16.0 font:t->ctRowB color:(hov ? t->whiteCG : t->blueCG) inContext:ctx];
                }
            } else {
                [self drawText:"Leave Slot Empty" atPoint:NSMakePoint(rr.origin.x + 8.0, rr.origin.y + 7.5)
                      maxWidth:rr.size.width - 16.0 font:t->ctSmall color:(hov ? t->whiteCG : t->mutedFG) inContext:ctx];
            }
        }
    }
}

- (void)renderSettingsInContext:(CGContextRef)ctx
                            geo:(const SBPopoverGeo *)gp
                          theme:(const SBDrawTheme *)t {
    BOOL isDark = t->isDark;
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    CGFloat mono = isDark ? 1.0 : 0.0;

    [self drawText:"SplitBar Settings" atPoint:NSMakePoint(16.0, H - 28.0) maxWidth:200.0 font:t->ctTitle color:t->fg inContext:ctx];
    [self drawPillButton:gp->setDone title:"Done" selected:YES hovered:(_hoveredHit == kSBHitSetDone)
                    font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];

    CGContextSetRGBFillColor(ctx, mono, mono, mono, isDark ? 0.10 : 0.08);
    CGContextFillRect(ctx, CGRectMake(12.0, H - 44.0, W - 24.0, 0.75));

    [self drawText:"DIVIDER RESIZE MODE" atPoint:NSMakePoint(14.0, NSMaxY(gp->setResizeLive) + 5.0)
          maxWidth:220.0 font:t->ctSmallB color:t->mutedFG inContext:ctx];
    [self drawPillButton:gp->setResizeLive title:"Live (~30 Hz)" selected:(_state.resizeMode == SBResizeModeLive)
                 hovered:(_hoveredHit == kSBHitSetResizeLive) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];
    [self drawPillButton:gp->setResizeOutline title:"Outline Preview" selected:(_state.resizeMode == SBResizeModeOutline)
                 hovered:(_hoveredHit == kSBHitSetResizeOutline) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];

    [self drawText:"FLOATING SPLIT DIVIDERS" atPoint:NSMakePoint(14.0, NSMaxY(gp->setDivShow) + 5.0)
          maxWidth:220.0 font:t->ctSmallB color:t->mutedFG inContext:ctx];
    [self drawPillButton:gp->setDivShow title:"Show on Split" selected:_state.showDividers
                 hovered:(_hoveredHit == kSBHitSetDivShow) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];
    [self drawPillButton:gp->setDivOff title:"Off (Hotkeys Only)" selected:!_state.showDividers
                 hovered:(_hoveredHit == kSBHitSetDivOff) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];

    [self drawText:"WINDOW GAP (GUTTER)" atPoint:NSMakePoint(14.0, NSMaxY(gp->setGaps[0]) + 5.0)
          maxWidth:220.0 font:t->ctSmallB color:t->mutedFG inContext:ctx];
    const char *gapLabels[4] = { "0 px", "4 px", "8 px", "12 px" };
    for (int i = 0; i < 4; i++) {
        [self drawPillButton:gp->setGaps[i] title:gapLabels[i] selected:(_state.config.innerGap == kGapChoices[i])
                     hovered:(_hoveredHit == kSBHitSetGap0 + i) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];
    }

    [self drawText:"SCREEN OUTER PADDING" atPoint:NSMakePoint(14.0, NSMaxY(gp->setPads[0]) + 5.0)
          maxWidth:220.0 font:t->ctSmallB color:t->mutedFG inContext:ctx];
    const char *padLabels[3] = { "0 px", "4 px", "8 px" };
    for (int i = 0; i < 3; i++) {
        [self drawPillButton:gp->setPads[i] title:padLabels[i] selected:(_state.config.outerPadding == kPadChoices[i])
                     hovered:(_hoveredHit == kSBHitSetPad0 + i) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];
    }

    [self drawText:"MAGNETIC SNAP (50% / 33% / 25%)" atPoint:NSMakePoint(14.0, NSMaxY(gp->setSnapOn) + 5.0)
          maxWidth:260.0 font:t->ctSmallB color:t->mutedFG inContext:ctx];
    [self drawPillButton:gp->setSnapOn title:"Snap On (Shift free)" selected:_state.magneticSnap
                 hovered:(_hoveredHit == kSBHitSetSnapOn) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];
    [self drawPillButton:gp->setSnapOff title:"Snap Off" selected:!_state.magneticSnap
                 hovered:(_hoveredHit == kSBHitSetSnapOff) font:t->ctSmallB color:t->fg accent:t->blueCG theme:t inContext:ctx];

    CGContextSetRGBFillColor(ctx, mono, mono, mono, isDark ? 0.10 : 0.08);
    CGContextFillRect(ctx, CGRectMake(12.0, 140.0, W - 24.0, 0.75));

    if (_state.accessibilityTrusted) {
        CGContextSetRGBFillColor(ctx, 0.19, 0.82, 0.35, 0.15);
        [self fillRoundedRect:gp->setAccess radius:6.0 inContext:ctx];
        [self drawCenteredText:"\xE2\x9C\x93 Accessibility Permission Granted" inRect:gp->setAccess font:t->ctSmallB color:t->greenCG inContext:ctx];
    } else {
        CGContextSetRGBFillColor(ctx, 1.0, 0.62, 0.04, (_hoveredHit == kSBHitSetAccess) ? 0.30 : 0.20);
        [self fillRoundedRect:gp->setAccess radius:6.0 inContext:ctx];
        [self drawCenteredText:"Grant Accessibility Permission \xE2\x86\x92" inRect:gp->setAccess font:t->ctSmallB color:t->amberCG inContext:ctx];
    }

    const char *loginText = "Launch at Login (Install in /Applications)";
    if (_state.launchAtLoginAvailable) {
        if (_state.launchAtLoginEnabled)               loginText = "\xE2\x9C\x93 Launch at Login: Enabled";
        else if (_state.launchAtLoginRequiresApproval) loginText = "Launch at Login: Approve in Settings \xE2\x86\x92";
        else                                           loginText = "Launch at Login: Off (Click to Enable)";
    }
    [self drawPillButton:gp->setLogin title:loginText selected:_state.launchAtLoginEnabled
                 hovered:(_hoveredHit == kSBHitSetLogin) font:t->ctSmallB color:t->secFG accent:t->blueCG theme:t inContext:ctx];

    CGContextSetRGBFillColor(ctx, 1.0, 0.27, 0.23, (_hoveredHit == kSBHitSetQuit) ? 0.28 : 0.15);
    [self fillRoundedRect:gp->setQuit radius:6.0 inContext:ctx];
    [self drawCenteredText:"Quit SplitBar (\xE2\x8C\x98Q)" inRect:gp->setQuit font:t->ctSmallB color:t->redCG inContext:ctx];

    char updText[48];
    CGColorRef updCol = t->secFG;
    if (_state.updateState == SBUpdateStateChecking) {
        snprintf(updText, sizeof(updText), "%s \xC2\xB7 Checking\xE2\x80\xA6", _state.versionText);
    } else if (_state.updateState == SBUpdateStateAvailable) {
        snprintf(updText, sizeof(updText), "Update %s \xE2\x86\x92", _state.latestVersion);
        updCol = t->greenCG;
    } else if (_state.updateState == SBUpdateStateUpToDate) {
        snprintf(updText, sizeof(updText), "%s \xC2\xB7 Up to Date", _state.versionText);
        updCol = t->greenCG;
    } else if (_state.updateState == SBUpdateStateOffline) {
        snprintf(updText, sizeof(updText), "%s \xC2\xB7 Offline", _state.versionText);
    } else {
        snprintf(updText, sizeof(updText), "%s \xC2\xB7 Check Updates", _state.versionText);
    }
    [self drawPillButton:gp->setUpdate title:updText selected:NO
                 hovered:(_hoveredHit == kSBHitSetUpdate) font:t->ctSmallB color:updCol accent:t->blueCG theme:t inContext:ctx];

    [self drawCenteredText:"Tip: Drag dividers live \xC2\xB7 Double-click = Equalize \xC2\xB7 Right-click = Swap"
                    inRect:NSMakeRect(8.0, 8.0, W - 16.0, 16.0) font:t->ctTiny color:t->mutedFG inContext:ctx];
}

- (void)renderContents {
    NSAppearance *app = self.effectiveAppearance ?: [NSAppearance currentDrawingAppearance];
    NSAppearanceName best = [app bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL isDark = [best isEqualToString:NSAppearanceNameDarkAqua];

    CGFloat scale = self.window.backingScaleFactor;
    if (scale < 1.0) scale = 2.0;

    CGImageRef img = [self renderSnapshotWithScale:scale dark:isDark];
    if (!img) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.contentsScale = scale;
    self.layer.contents = (__bridge id)img;
    [CATransaction commit];
    CGImageRelease(img);
}

@end
