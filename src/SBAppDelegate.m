#import "SBAppDelegate.h"
#import "SBDividerOverlay.h"
#import "SBEngine.h"
#import "SBHotKey.h"
#import "SBPopover.h"
#import "SBStatusDisplay.h"
#import "SBWindowManager.h"

#import <ServiceManagement/ServiceManagement.h>
#include <malloc/malloc.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static NSString *const kPrefLayoutType   = @"LayoutType";
static NSString *const kPrefInnerGap     = @"InnerGap";
static NSString *const kPrefOuterPadding = @"OuterPadding";
static NSString *const kPrefShowDividers = @"ShowDividers";
static NSString *const kPrefResizeMode   = @"ResizeMode";
static NSString *const kPrefMagneticSnap = @"MagneticSnap";

static double sb_app_monotonic_now(void) {
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9;
}

@interface SBAppDelegate () <SBPopoverDelegate, SBDividerOverlayDelegate, NSWindowDelegate>
@end

@implementation SBAppDelegate {
    NSStatusItem               *_statusItem;
    SBStatusDisplayView        *_displayView;
    SBHotKey                   *_hotKey;
    SBWindowManager            *_windowManager;
    SBDividerOverlayController *_dividerOverlay;

    NSString                   *_dataDir;
    NSString                   *_presetsPath;
    SBCustomPresetStore         _presetStore;
    SBUndoStack                 _undoStack;

    // Split configuration & active session
    SBLayoutConfig              _config;
    BOOL                        _splitActive;
    uint32_t                    _activeDisplayId;
    NSMutableArray             *_slots;              // Always 4 elements: SBWindowInfo or NSNull
    NSArray<SBWindowInfo *>    *_enumeratedWindows;  // Snapshot for popover

    // User Preferences
    BOOL                        _showDividers;
    SBResizeMode                _resizeMode;
    BOOL                        _magneticSnap;
    BOOL                        _sleepingOrLocked;

    // Ephemeral Popover
    SBKeyPanel                 *_panel;
    BOOL                        _panelBecameKey;
    id                          _globalClickMonitor;
    double                      _lastAutoCloseMonotonic;
    NSPoint                     _lastAutoCloseMouse;
    NSRunningApplication       *_previousFrontmostApp;

    // Cached IPC / Update state
    BOOL                        _cachedLaunchAtLoginAvailable;
    BOOL                        _cachedLaunchAtLoginEnabled;
    BOOL                        _cachedLaunchAtLoginRequiresApproval;
    SBUpdateCheckState          _updateState;
    char                        _statusBanner[96];
    char                        _versionText[16];
    char                        _latestVersion[16];
}

// -----------------------------------------------------------------------------
// Application Lifecycle
// -----------------------------------------------------------------------------

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [[NSAppleEventManager sharedAppleEventManager]
        setEventHandler:self
            andSelector:@selector(handleGetURLEvent:withReplyEvent:)
          forEventClass:kInternetEventClass
             andEventID:kAEGetURL];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self loadPreferences];

    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if ([ver isKindOfClass:[NSString class]] && ver.length > 0) {
        snprintf(_versionText, sizeof(_versionText), "v%s", ver.UTF8String);
    } else {
        strlcpy(_versionText, "v1.0.0", sizeof(_versionText));
    }

    NSArray<NSString *> *appSup = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                                      NSUserDomainMask, YES);
    NSString *baseDir = appSup.firstObject ?: NSTemporaryDirectory();
    _dataDir = [baseDir stringByAppendingPathComponent:@"SplitBar"];
    _presetsPath = [_dataDir stringByAppendingPathComponent:@"presets.bin"];

    sb_presets_init(&_presetStore);
    sb_presets_load_file(&_presetStore, _presetsPath.fileSystemRepresentation);
    sb_undo_init(&_undoStack);

    _slots = [NSMutableArray arrayWithObjects:[NSNull null], [NSNull null], [NSNull null], [NSNull null], nil];
    _enumeratedWindows = @[];

    _windowManager = [[SBWindowManager alloc] init];
    _dividerOverlay = [[SBDividerOverlayController alloc] init];
    _dividerOverlay.delegate = self;
    _dividerOverlay.resizeMode = _resizeMode;

    // Compact fixed-width status bar item (26 pt)
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:26.0];
    NSStatusBarButton *btn = _statusItem.button;
    if (btn) {
        btn.target = self;
        btn.action = @selector(handleStatusItemClick:);
        [btn sendActionOn:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)];

        _displayView = [[SBStatusDisplayView alloc] initWithFrame:btn.bounds];
        _displayView.autoresizingMask = (NSViewWidthSizable | NSViewHeightSizable);
        [btn addSubview:_displayView];
    }

    __weak typeof(self) weakSelf = self;
    _hotKey = [[SBHotKey alloc] init];
    _hotKey.onAction = ^(SBHotKeyAction action) {
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s handleGlobalHotKeyAction:action];
    };
    [_hotKey registerAllHotKeys];

    // Event-driven workspace, space, display, sleep & lock observers (0.0% idle CPU)
    NSNotificationCenter *wsNC = [[NSWorkspace sharedWorkspace] notificationCenter];
    [wsNC addObserver:self selector:@selector(handleAppDidActivate:)
                 name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [wsNC addObserver:self selector:@selector(handleActiveSpaceDidChange:)
                 name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [wsNC addObserver:self selector:@selector(handleSystemWillSleep:)
                 name:NSWorkspaceWillSleepNotification object:nil];
    [wsNC addObserver:self selector:@selector(handleSystemDidWake:)
                 name:NSWorkspaceDidWakeNotification object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleScreenParamsChanged:)
                                                 name:NSApplicationDidChangeScreenParametersNotification
                                               object:nil];

    NSDistributedNotificationCenter *dnc = [NSDistributedNotificationCenter defaultCenter];
    [dnc addObserver:self selector:@selector(handleScreenLocked:)
                name:@"com.apple.screenIsLocked" object:nil];
    [dnc addObserver:self selector:@selector(handleScreenUnlocked:)
                name:@"com.apple.screenIsUnlocked" object:nil];

    [self refreshLaunchAtLoginCache];
    [self updateStatusTooltip];

    // Return startup transient allocations promptly
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(800 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        malloc_zone_pressure_relief(NULL, 0);
    });

    // Silent one-shot out-of-process update check 10s after launch
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (s) [s checkForUpdatesInteractive:NO];
    });
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [_hotKey unregisterAll];
    [_windowManager stopObserving];
    [_dividerOverlay hideAndRelease];
    [self closePopover];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender; (void)flag;
    if (!_panel) {
        [self openPopoverAnchoredToMenuBar:YES];
    }
    return YES;
}

// -----------------------------------------------------------------------------
// Preferences
// -----------------------------------------------------------------------------

- (void)loadPreferences {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    NSNumber *lt = [ud objectForKey:kPrefLayoutType];
    int ltVal = lt ? lt.intValue : (int)SBLayout2Cols;
    if (ltVal < 0 || ltVal >= SBLayoutCount) ltVal = (int)SBLayout2Cols;

    NSNumber *ig = [ud objectForKey:kPrefInnerGap];
    int gap = ig ? sb_clamp_gap(ig.intValue) : 8;

    NSNumber *op = [ud objectForKey:kPrefOuterPadding];
    int pad = op ? sb_clamp_padding(op.intValue) : 4;

    _config = sb_layout_default_config((SBLayoutType)ltVal, gap, pad);

    NSNumber *sd = [ud objectForKey:kPrefShowDividers];
    _showDividers = sd ? sd.boolValue : YES;

    NSNumber *rm = [ud objectForKey:kPrefResizeMode];
    int rmVal = rm ? rm.intValue : (int)SBResizeModeLive;
    _resizeMode = (rmVal == SBResizeModeOutline) ? SBResizeModeOutline : SBResizeModeLive;

    NSNumber *ms = [ud objectForKey:kPrefMagneticSnap];
    _magneticSnap = ms ? ms.boolValue : YES;
}

- (void)savePreferences {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:(NSInteger)_config.type forKey:kPrefLayoutType];
    [ud setInteger:(NSInteger)_config.innerGap forKey:kPrefInnerGap];
    [ud setInteger:(NSInteger)_config.outerPadding forKey:kPrefOuterPadding];
    [ud setBool:_showDividers forKey:kPrefShowDividers];
    [ud setInteger:(NSInteger)_resizeMode forKey:kPrefResizeMode];
    [ud setBool:_magneticSnap forKey:kPrefMagneticSnap];
}

// -----------------------------------------------------------------------------
// Workspace, Space, Display, Sleep & Lock Observers
// -----------------------------------------------------------------------------

- (void)handleAppDidActivate:(NSNotification *)note {
    (void)note;
    [self updateDividerVisibility];
}

- (void)handleActiveSpaceDidChange:(NSNotification *)note {
    (void)note;
    [self updateDividerVisibility];
}

- (void)handleScreenParamsChanged:(NSNotification *)note {
    (void)note;
    if (!_splitActive) return;
    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId];
    if (!scr) {
        [self releaseActiveSplit];
        return;
    }
    [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
}

- (void)handleSystemWillSleep:(NSNotification *)note {
    (void)note;
    _sleepingOrLocked = YES;
    [self closePopover];
    [_dividerOverlay setVisible:NO];
}

- (void)handleSystemDidWake:(NSNotification *)note {
    (void)note;
    _sleepingOrLocked = NO;
    [self updateDividerVisibility];
}

- (void)handleScreenLocked:(NSNotification *)note {
    (void)note;
    _sleepingOrLocked = YES;
    [self closePopover];
    [_dividerOverlay setVisible:NO];
}

- (void)handleScreenUnlocked:(NSNotification *)note {
    (void)note;
    _sleepingOrLocked = NO;
    [self updateDividerVisibility];
}

// -----------------------------------------------------------------------------
// Slot Helpers & Split Execution
// -----------------------------------------------------------------------------

- (SBWindowInfo *)slotWindowAt:(int)index {
    if (index < 0 || index >= kSBMaxPanes) return nil;
    id obj = _slots[(NSUInteger)index];
    return [obj isKindOfClass:[SBWindowInfo class]] ? (SBWindowInfo *)obj : nil;
}

- (NSArray<SBWindowInfo *> *)activeAssignedWindows {
    int count = sb_layout_pane_count(_config.type);
    NSMutableArray<SBWindowInfo *> *res = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int i = 0; i < count; i++) {
        SBWindowInfo *w = [self slotWindowAt:i];
        if (w) [res addObject:w];
    }
    return res;
}

- (void)collectMinSizes:(SBSize[kSBMaxPanes])outMins {
    for (int i = 0; i < kSBMaxPanes; i++) {
        SBWindowInfo *w = [self slotWindowAt:i];
        outMins[i] = w ? w.knownMinSize : (SBSize){ 0.0, 0.0 };
    }
}

- (void)refreshWindowsAndPopulateSlotsForScreen:(NSScreen *)screen forceRefill:(BOOL)forceRefill {
    if (!screen) screen = [SBWindowManager activeScreen];
    uint32_t dispId = [SBWindowManager displayIdForScreen:screen];
    BOOL displayChanged = (_activeDisplayId != 0 && _activeDisplayId != dispId);
    _activeDisplayId = dispId;

    _enumeratedWindows = [_windowManager enumerateWindowsOnScreen:screen];
    int need = sb_layout_pane_count(_config.type);

    if (forceRefill || !_splitActive || displayChanged) {
        for (int i = 0; i < kSBMaxPanes; i++) {
            _slots[(NSUInteger)i] = (i < need && (NSUInteger)i < _enumeratedWindows.count)
                                    ? _enumeratedWindows[(NSUInteger)i]
                                    : [NSNull null];
        }
        return;
    }

    // Preserve currently assigned windows that are still alive on this display
    NSMutableArray<SBWindowInfo *> *used = [NSMutableArray arrayWithCapacity:kSBMaxPanes];
    for (int i = 0; i < kSBMaxPanes; i++) {
        SBWindowInfo *cur = [self slotWindowAt:i];
        SBWindowInfo *fresh = nil;
        if (cur) {
            for (SBWindowInfo *cand in _enumeratedWindows) {
                if ([cur isSameWindowAs:cand]) {
                    cand.knownMinSize = cur.knownMinSize;
                    fresh = cand;
                    break;
                }
            }
        }
        if (fresh) {
            _slots[(NSUInteger)i] = fresh;
            [used addObject:fresh];
        } else {
            _slots[(NSUInteger)i] = [NSNull null];
        }
    }

    // Fill any empty needed slots with top unused windows
    for (int i = 0; i < need; i++) {
        if ([self slotWindowAt:i] != nil) continue;
        for (SBWindowInfo *cand in _enumeratedWindows) {
            BOOL taken = NO;
            for (SBWindowInfo *u in used) {
                if ([u isSameWindowAs:cand]) { taken = YES; break; }
            }
            if (!taken) {
                _slots[(NSUInteger)i] = cand;
                [used addObject:cand];
                break;
            }
        }
    }
}

- (BOOL)isSplitVisibleOnCurrentSpace {
    NSArray<SBWindowInfo *> *assigned = [self activeAssignedWindows];
    if (assigned.count == 0) return NO;

    CFArrayRef cgList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
                                                   kCGNullWindowID);
    if (!cgList) return YES;

    BOOL found = NO;
    CFIndex count = CFArrayGetCount(cgList);
    for (CFIndex i = 0; i < count && !found; i++) {
        NSDictionary *dict = (__bridge NSDictionary *)CFArrayGetValueAtIndex(cgList, i);
        uint32_t wid = [dict[(__bridge id)kCGWindowNumber] unsignedIntValue];
        for (SBWindowInfo *w in assigned) {
            if (w.cgWindowId != 0 && w.cgWindowId == wid) {
                found = YES;
                break;
            }
        }
    }
    CFRelease(cgList);
    return found;
}

- (BOOL)shouldShowDividersRightNow {
    if (!_splitActive || !_showDividers || _sleepingOrLocked) return NO;
    if (_dividerOverlay.isDragging) return YES;
    if (_panel) return YES;

    NSRunningApplication *front = [NSWorkspace sharedWorkspace].frontmostApplication;
    if (!front) return NO;
    pid_t fpid = front.processIdentifier;
    if (fpid == [NSRunningApplication currentApplication].processIdentifier) return YES;

    BOOL belongsToSplit = NO;
    for (SBWindowInfo *w in [self activeAssignedWindows]) {
        if (w.pid == fpid) {
            belongsToSplit = YES;
            break;
        }
    }
    if (!belongsToSplit) return NO;
    return [self isSplitVisibleOnCurrentSpace];
}

- (void)updateDividerVisibility {
    if (!_splitActive) {
        [_dividerOverlay hideAndRelease];
        return;
    }
    [_dividerOverlay setVisible:[self shouldShowDividersRightNow]];
}

- (BOOL)ensureLiveAXElementsForScreen:(NSScreen *)scr {
    int count = sb_layout_pane_count(_config.type);
    BOOL needsRebind = NO;
    int validCount = 0;
    for (int i = 0; i < count; i++) {
        SBWindowInfo *w = [self slotWindowAt:i];
        if (!w) continue;
        SBRect tmp;
        if (!w.axElement || ![_windowManager readCurrentFrameForWindow:w outFrame:&tmp]) {
            needsRebind = YES;
        } else {
            validCount++;
        }
    }
    if (!needsRebind && validCount > 0) return YES;

    // Re-enumerate fresh AXUIElement handles while preserving existing slot window identities
    NSArray<SBWindowInfo *> *freshList = [_windowManager enumerateWindowsOnScreen:scr];
    _enumeratedWindows = freshList;
    NSMutableArray<SBWindowInfo *> *used = [NSMutableArray arrayWithCapacity:kSBMaxPanes];
    int bound = 0;

    for (int i = 0; i < count; i++) {
        SBWindowInfo *cur = [self slotWindowAt:i];
        SBWindowInfo *match = nil;
        if (cur) {
            for (SBWindowInfo *cand in freshList) {
                if ([cur isSameWindowAs:cand] && cand.axElement != NULL) {
                    cand.knownMinSize = cur.knownMinSize;
                    match = cand;
                    break;
                }
            }
            if (!match) {
                for (SBWindowInfo *cand in freshList) {
                    if (cand.pid == cur.pid && cand.axElement != NULL && ![used containsObject:cand]) {
                        match = cand;
                        break;
                    }
                }
            }
        }
        if (match) {
            _slots[(NSUInteger)i] = match;
            [used addObject:match];
            bound++;
        } else {
            _slots[(NSUInteger)i] = [NSNull null];
        }
    }

    // Fill empty needed slots with top unused windows
    for (int i = 0; i < count; i++) {
        if ([self slotWindowAt:i] != nil) continue;
        for (SBWindowInfo *cand in freshList) {
            if (cand.axElement == NULL) continue;
            BOOL taken = NO;
            for (SBWindowInfo *u in used) {
                if ([u isSameWindowAs:cand]) { taken = YES; break; }
            }
            if (!taken) {
                _slots[(NSUInteger)i] = cand;
                [used addObject:cand];
                bound++;
                break;
            }
        }
    }
    return (bound > 0);
}

- (BOOL)applyCurrentSplitCaptureUndo:(BOOL)captureUndo raiseWindows:(BOOL)raiseWindows {
    if (![SBWindowManager isAccessibilityTrusted]) {
        strlcpy(_statusBanner, "Grant Accessibility to arrange windows \xE2\x86\x92", sizeof(_statusBanner));
        if (!_panel) [self openPopoverAnchoredToMenuBar:YES];
        else [self refreshPopoverIfOpen];
        return NO;
    }

    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
    _activeDisplayId = [SBWindowManager displayIdForScreen:scr];
    SBRect container = [SBWindowManager visibleAXFrameForScreen:scr];
    double primaryH = [SBWindowManager primaryDisplayHeight];

    if (![self ensureLiveAXElementsForScreen:scr]) {
        strlcpy(_statusBanner, "Re-toggle SplitBar in Accessibility Settings \xE2\x86\x92", sizeof(_statusBanner));
        [self refreshPopoverIfOpen];
        return NO;
    }

    NSArray<SBWindowInfo *> *assigned = [self activeAssignedWindows];
    if (assigned.count == 0) return NO;

    if (captureUndo) {
        SBUndoSnapshot snap;
        memset(&snap, 0, sizeof(snap));
        snap.displayId = _activeDisplayId;
        int n = sb_layout_pane_count(_config.type);
        for (int i = 0; i < n; i++) {
            SBWindowInfo *w = [self slotWindowAt:i];
            if (!w) continue;
            SBRect curF = w.frame;
            [_windowManager readCurrentFrameForWindow:w outFrame:&curF];
            snap.entries[snap.count].pid = w.pid;
            snap.entries[snap.count].cgWindowId = w.cgWindowId;
            snap.entries[snap.count].frame = curF;
            snap.count++;
        }
        if (snap.count > 0) sb_undo_push(&_undoStack, &snap);
    }

    SBSize mins[kSBMaxPanes];
    [self collectMinSizes:mins];

    SBRect panes[kSBMaxPanes];
    SBDividerSpec divs[kSBMaxDividers];
    int divCount = 0;
    int paneCount = sb_layout_compute(&_config, container, mins, panes, divs, &divCount);
    if (paneCount <= 0) return NO;

    int appliedCount = 0;
    AXError lastErr = kAXErrorSuccess;
    BOOL anyClamped = NO;
    for (int i = 0; i < paneCount; i++) {
        SBWindowInfo *w = [self slotWindowAt:i];
        if (!w) continue;
        SBRect actual;
        AXError err = kAXErrorSuccess;
        if ([_windowManager applyFrame:panes[i] toWindow:w actualFrameOut:&actual errorOut:&err]) {
            appliedCount++;
            if (w.knownMinSize.w > panes[i].w + 8.0 || w.knownMinSize.h > panes[i].h + 8.0) {
                anyClamped = YES;
            }
        } else if (err != kAXErrorSuccess) {
            lastErr = err;
        }
    }

    if (appliedCount == 0) {
        if (lastErr == kAXErrorAPIDisabled || lastErr == kAXErrorCannotComplete) {
            strlcpy(_statusBanner, "Re-toggle SplitBar in Accessibility Settings \xE2\x86\x92", sizeof(_statusBanner));
        } else {
            strlcpy(_statusBanner, "Could not resize selected windows (check Accessibility)", sizeof(_statusBanner));
        }
        [self refreshPopoverIfOpen];
        return NO;
    }

    // Re-compute once if an app enforced a genuine minimum width/height so siblings never overlap
    if (anyClamped) {
        [self collectMinSizes:mins];
        sb_layout_compute(&_config, container, mins, panes, divs, &divCount);
        for (int i = 0; i < paneCount; i++) {
            SBWindowInfo *w = [self slotWindowAt:i];
            if (w) [_windowManager applyFrame:panes[i] toWindow:w actualFrameOut:NULL errorOut:NULL];
        }
    }

    _statusBanner[0] = '\0';
    _splitActive = YES;
    [self savePreferences];

    // Observe active split windows for close/minimize (event-driven, 0% CPU)
    __weak typeof(self) weakSelf = self;
    [_windowManager observeWindows:assigned onInvalidated:^(pid_t pid, AXUIElementRef element) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s->_splitActive) return;
        BOOL affected = NO;
        for (int i = 0; i < kSBMaxPanes; i++) {
            SBWindowInfo *w = [s slotWindowAt:i];
            if (w && w.pid == pid && w.axElement && CFEqual(w.axElement, element)) {
                s->_slots[(NSUInteger)i] = [NSNull null];
                affected = YES;
            }
        }
        if (affected) {
            if ([s activeAssignedWindows].count < 2) {
                [s releaseActiveSplit];
            } else {
                [s refreshPopoverIfOpen];
            }
        }
    }];

    [_dividerOverlay updateWithDividers:divs
                                  count:divCount
                   primaryDisplayHeight:primaryH
                                visible:[self shouldShowDividersRightNow]];

    if (raiseWindows) {
        [_windowManager raiseWindows:assigned completion:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s updateDividerVisibility];
        }];
    }

    [_displayView setActiveSplit:YES layoutType:_config.type];
    [_displayView flashApplied];
    [self updateStatusTooltip];
    [self refreshPopoverIfOpen];
    return YES;
}

- (void)releaseActiveSplit {
    _splitActive = NO;
    [_windowManager stopObserving];
    [_dividerOverlay hideAndRelease];
    [_displayView setActiveSplit:NO layoutType:_config.type];
    [self updateStatusTooltip];
    [self refreshPopoverIfOpen];
}

// -----------------------------------------------------------------------------
// Global Hotkey Handling
// -----------------------------------------------------------------------------

- (void)handleGlobalHotKeyAction:(SBHotKeyAction)action {
    switch (action) {
        case SBHotKeyTogglePopover:
            if (_panel) {
                [self popoverDidRequestClose];
            } else {
                [self capturePreviousFrontmostApp];
                [self openPopoverAnchoredToMenuBar:YES];
            }
            break;

        case SBHotKeySplit2:
            [self triggerQuickSplitPaneCount:2];
            break;

        case SBHotKeySplit3:
            [self triggerQuickSplitPaneCount:3];
            break;

        case SBHotKeySplit4:
            [self triggerQuickSplitPaneCount:4];
            break;

        case SBHotKeyNudgeLeft:
            [self nudgeActiveSplitDX:-1 dY:0];
            break;
        case SBHotKeyNudgeRight:
            [self nudgeActiveSplitDX:1 dY:0];
            break;
        case SBHotKeyNudgeUp:
            [self nudgeActiveSplitDX:0 dY:-1];
            break;
        case SBHotKeyNudgeDown:
            [self nudgeActiveSplitDX:0 dY:1];
            break;

        case SBHotKeyEqualize:
            [self popoverDidEqualize];
            break;

        case SBHotKeySwap:
            [self rotateActiveSlots];
            break;

        case SBHotKeyUndo:
            [self popoverDidUndo];
            break;

        case SBHotKeyRelease:
            [self releaseActiveSplit];
            break;
    }
}

- (void)triggerQuickSplitPaneCount:(int)paneCount {
    SBLayoutType targetType = sb_layout_default_for_pane_count(paneCount);
    if (sb_layout_pane_count(_config.type) != paneCount) {
        _config = sb_layout_default_config(targetType, _config.innerGap, _config.outerPadding);
    }
    NSScreen *scr = [SBWindowManager activeScreen];
    [self refreshWindowsAndPopulateSlotsForScreen:scr forceRefill:YES];
    [self applyCurrentSplitCaptureUndo:YES raiseWindows:YES];
}

- (void)nudgeActiveSplitDX:(int)dx dY:(int)dy {
    if (!_splitActive) return;
    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
    SBRect container = [SBWindowManager visibleAXFrameForScreen:scr];
    SBSize mins[kSBMaxPanes];
    [self collectMinSizes:mins];
    if (sb_layout_nudge(&_config, dx, dy, 0.05, container, mins)) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    }
}

- (void)rotateActiveSlots {
    int n = sb_layout_pane_count(_config.type);
    if (n < 2) return;
    id first = _slots[0];
    for (int i = 0; i < n - 1; i++) {
        _slots[(NSUInteger)i] = _slots[(NSUInteger)(i + 1)];
    }
    _slots[(NSUInteger)(n - 1)] = first;
    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

// -----------------------------------------------------------------------------
// SBDividerOverlayDelegate (Chrome-Style Live & Outline Dragging)
// -----------------------------------------------------------------------------

- (void)dividerOverlayDidDragIndex:(int)dividerIndex
                          pointerX:(double)axX
                          pointerY:(double)axY
                           altHeld:(BOOL)altHeld
                         shiftHeld:(BOOL)shiftHeld
                           isFinal:(BOOL)isFinal {
    if (!_splitActive) return;
    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
    SBRect container = [SBWindowManager visibleAXFrameForScreen:scr];
    double primaryH = [SBWindowManager primaryDisplayHeight];

    SBSize mins[kSBMaxPanes];
    [self collectMinSizes:mins];

    bool snapped = false;
    bool changed = sb_layout_drag_divider(&_config, dividerIndex, container, axX, axY,
                                          altHeld, shiftHeld, _magneticSnap, mins, &snapped);

    SBRect panes[kSBMaxPanes];
    SBDividerSpec divs[kSBMaxDividers];
    int divCount = 0;
    int paneCount = sb_layout_compute(&_config, container, mins, panes, divs, &divCount);
    if (paneCount <= 0) return;

    if (!isFinal) {
        NSString *badge = @"";
        if (dividerIndex >= 0 && dividerIndex < divCount) {
            SBDividerSpec d = divs[dividerIndex];
            if (d.axis == SBDividerCross) {
                badge = [NSString stringWithFormat:@"%d%% \xC3\x97 %d%%", d.pctA, d.pctB];
            } else {
                badge = [NSString stringWithFormat:@"%d%% \xE2\x94\x82 %d%%", d.pctA, d.pctB];
            }
        }

        NSMutableArray<NSString *> *labels = [NSMutableArray arrayWithCapacity:(NSUInteger)paneCount];
        for (int i = 0; i < paneCount; i++) {
            SBWindowInfo *w = [self slotWindowAt:i];
            NSString *name = w ? w.appName : @"Empty";
            [labels addObject:[NSString stringWithFormat:@"%d \xC2\xB7 %@", i + 1, name]];
        }

        [_dividerOverlay updateWithDividers:divs count:divCount primaryDisplayHeight:primaryH visible:YES];
        [_dividerOverlay updateDragFeedbackWithPanes:panes
                                           paneCount:paneCount
                                          paneLabels:labels
                                           container:container
                                primaryDisplayHeight:primaryH
                                           badgeText:badge
                                           pointerAX:CGPointMake(axX, axY)
                                             snapped:snapped];

        if (changed && _resizeMode == SBResizeModeLive) {
            for (int i = 0; i < paneCount; i++) {
                SBWindowInfo *w = [self slotWindowAt:i];
                if (w) [_windowManager applyFrame:panes[i] toWindow:w actualFrameOut:NULL errorOut:NULL];
            }
        }
    } else {
        // Final exact apply on mouse-up (both Live and Outline modes)
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    }
}

- (void)dividerOverlayDidDoubleClickIndex:(int)dividerIndex {
    (void)dividerIndex;
    [self popoverDidEqualize];
}

- (void)dividerOverlayDidRightClickSwapIndex:(int)dividerIndex {
    if (!_splitActive) return;
    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
    SBRect container = [SBWindowManager visibleAXFrameForScreen:scr];
    SBRect panes[kSBMaxPanes];
    SBDividerSpec divs[kSBMaxDividers];
    int divCount = 0;
    sb_layout_compute(&_config, container, NULL, panes, divs, &divCount);
    if (dividerIndex >= 0 && dividerIndex < divCount) {
        [self popoverDidSwapSlot:divs[dividerIndex].paneA withSlot:divs[dividerIndex].paneB];
    }
}

// -----------------------------------------------------------------------------
// Status Bar, Tooltip & Ephemeral Popover Lifecycle
// -----------------------------------------------------------------------------

- (void)updateStatusTooltip {
    NSStatusBarButton *btn = _statusItem.button;
    if (!btn) return;
    NSString *tip;
    if (_splitActive) {
        char sum[32];
        sb_layout_format_summary(&_config, sum, sizeof(sum));
        tip = [NSString stringWithFormat:@"SplitBar \xE2\x80\x94 %s (%s \xC2\xB7 \xE2\x8C\x83\xE2\x8C\xA5Space \xC2\xB7 Right-click to release)",
               sb_layout_name(_config.type), sum];
    } else {
        tip = @"SplitBar \xE2\x80\x94 Chrome-style Split View (\xE2\x8C\x83\xE2\x8C\xA5Space \xC2\xB7 Right-click for quick 2-split)";
    }
    btn.toolTip = tip;
    [btn setAccessibilityLabel:tip];
}

- (void)refreshLaunchAtLoginCache {
    if (@available(macOS 13.0, *)) {
        BOOL isApp = [[[NSBundle mainBundle] bundleURL].pathExtension isEqualToString:@"app"];
        _cachedLaunchAtLoginAvailable = isApp;
        if (isApp) {
            SMAppServiceStatus st = [SMAppService mainAppService].status;
            _cachedLaunchAtLoginEnabled = (st == SMAppServiceStatusEnabled);
            _cachedLaunchAtLoginRequiresApproval = (st == SMAppServiceStatusRequiresApproval);
        } else {
            _cachedLaunchAtLoginEnabled = NO;
            _cachedLaunchAtLoginRequiresApproval = NO;
        }
    } else {
        _cachedLaunchAtLoginAvailable = NO;
        _cachedLaunchAtLoginEnabled = NO;
        _cachedLaunchAtLoginRequiresApproval = NO;
    }
}

- (SBPopoverState)currentPopoverState {
    SBPopoverState st;
    memset(&st, 0, sizeof(st));
    st.config = _config;
    st.splitActive = _splitActive;
    st.canUndo = sb_undo_can_pop(&_undoStack);
    st.accessibilityTrusted = [SBWindowManager isAccessibilityTrusted];
    st.showDividers = _showDividers;
    st.resizeMode = _resizeMode;
    st.magneticSnap = _magneticSnap;
    st.launchAtLoginAvailable = _cachedLaunchAtLoginAvailable;
    st.launchAtLoginEnabled = _cachedLaunchAtLoginEnabled;
    st.launchAtLoginRequiresApproval = _cachedLaunchAtLoginRequiresApproval;
    st.updateState = _updateState;

    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
    NSString *dLabel = [SBWindowManager displayLabelForScreen:scr];
    if (dLabel.length > 0) strlcpy(st.displayLabel, dLabel.UTF8String, sizeof(st.displayLabel));
    strlcpy(st.statusBanner, _statusBanner, sizeof(st.statusBanner));
    strlcpy(st.versionText, _versionText, sizeof(st.versionText));
    strlcpy(st.latestVersion, _latestVersion, sizeof(st.latestVersion));
    return st;
}

- (void)syncPopoverHeightAndReload {
    if (!_panel || ![_panel.contentView isKindOfClass:[SBPopoverView class]]) return;
    SBPopoverState st = [self currentPopoverState];
    BOOL showBanner = (!st.accessibilityTrusted || st.statusBanner[0] != '\0');
    CGFloat wantH = [SBPopoverView popoverHeightForBanner:showBanner savedCount:_presetStore.count];
    NSRect f = _panel.frame;
    if (fabs(f.size.height - wantH) > 1.0) {
        CGFloat dh = wantH - f.size.height;
        f.origin.y -= dh;
        f.size.height = wantH;
        // Clamp cleanly inside screen visibleFrame
        NSScreen *scr = _panel.screen ?: [SBWindowManager activeScreen];
        if (scr && f.origin.y < scr.visibleFrame.origin.y + 6.0) {
            f.origin.y = scr.visibleFrame.origin.y + 6.0;
        }
        [_panel setFrame:f display:NO];
        _panel.contentView.frame = NSMakeRect(0, 0, f.size.width, f.size.height);
    }
    [(SBPopoverView *)_panel.contentView reloadWithState:&st
                                                 windows:_enumeratedWindows
                                           assignedSlots:_slots
                                                 presets:&_presetStore];
}

- (void)refreshPopoverIfOpen {
    [self syncPopoverHeightAndReload];
}

- (void)capturePreviousFrontmostApp {
    NSRunningApplication *front = [NSWorkspace sharedWorkspace].frontmostApplication;
    if (front && front.processIdentifier != [NSRunningApplication currentApplication].processIdentifier) {
        _previousFrontmostApp = front;
    }
}

- (void)handleStatusItemClick:(id)sender {
    (void)sender;
    NSEvent *ev = [NSApp currentEvent];
    BOOL isQuick = ev && (ev.type == NSEventTypeRightMouseDown ||
                          ev.type == NSEventTypeRightMouseUp ||
                          (ev.modifierFlags & (NSEventModifierFlagOption | NSEventModifierFlagControl)));
    if (isQuick) {
        _lastAutoCloseMonotonic = 0.0;
        [self closePopover];
        if (_splitActive) {
            [self releaseActiveSplit];
        } else {
            [self triggerQuickSplitPaneCount:2];
        }
        return;
    }

    if (_panel) {
        _lastAutoCloseMonotonic = 0.0;
        [self closePopover];
        return;
    }
    if (_lastAutoCloseMonotonic > 0.0) {
        double dt = sb_app_monotonic_now() - _lastAutoCloseMonotonic;
        NSPoint mouse = [NSEvent mouseLocation];
        _lastAutoCloseMonotonic = 0.0;
        if (dt < 0.30 &&
            fabs(mouse.x - _lastAutoCloseMouse.x) <= 16.0 &&
            fabs(mouse.y - _lastAutoCloseMouse.y) <= 16.0) {
            return;
        }
    }

    [self capturePreviousFrontmostApp];
    [self openPopoverAnchoredToMenuBar:YES];
}

- (void)autoClosePopover {
    if (!_panel) return;
    _lastAutoCloseMonotonic = sb_app_monotonic_now();
    _lastAutoCloseMouse = [NSEvent mouseLocation];
    [self closePopover];
}

- (void)openPopoverAnchoredToMenuBar:(BOOL)anchorMenuBar {
    if (_panel) return;

    NSScreen *screen = [SBWindowManager activeScreen];
    _statusBanner[0] = '\0';
    [self refreshWindowsAndPopulateSlotsForScreen:screen forceRefill:NO];
    [self refreshLaunchAtLoginCache];
    if (_updateState == SBUpdateStateUpToDate || _updateState == SBUpdateStateOffline) {
        _updateState = SBUpdateStateIdle;
    }

    SBPopoverState st = [self currentPopoverState];
    CGFloat w = [SBPopoverView popoverWidth];
    BOOL showBanner = (!st.accessibilityTrusted || st.statusBanner[0] != '\0');
    CGFloat h = [SBPopoverView popoverHeightForBanner:showBanner savedCount:_presetStore.count];

    NSStatusBarButton *btn = _statusItem.button;
    NSRect vf = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 875);
    NSPoint mouse = [NSEvent mouseLocation];

    CGFloat x = 0.0, y = 0.0;
    if (anchorMenuBar && btn.window) {
        NSRect btnRect = [btn.window convertRectToScreen:[btn convertRect:btn.bounds toView:nil]];
        if (btnRect.size.width > 0 && screen && NSIntersectsRect(btnRect, screen.frame) && btnRect.origin.y >= NSMaxY(vf) - 44.0) {
            x = NSMidX(btnRect) - w * 0.5;
            y = NSMinY(btnRect) - h - 4.0;
        } else {
            x = mouse.x - w * 0.5;
            y = NSMaxY(vf) - h - 4.0;
        }
    } else {
        x = vf.origin.x + (vf.size.width - w) * 0.5;
        y = vf.origin.y + (vf.size.height - h) * 0.58;
    }

    if (x + w > NSMaxX(vf) - 6.0) x = NSMaxX(vf) - w - 6.0;
    if (x < vf.origin.x + 6.0)    x = vf.origin.x + 6.0;
    if (y + h > NSMaxY(vf) - 4.0) y = NSMaxY(vf) - h - 4.0;
    if (y < vf.origin.y + 6.0)    y = vf.origin.y + 6.0;

    SBKeyPanel *panel = [[SBKeyPanel alloc] initWithContentRect:NSMakeRect(x, y, w, h)
                                                      styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
    panel.level = NSPopUpMenuWindowLevel;
    panel.collectionBehavior = (NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorTransient |
                                NSWindowCollectionBehaviorFullScreenAuxiliary);
    panel.hidesOnDeactivate = NO;
    panel.becomesKeyOnlyIfNeeded = NO;
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.acceptsMouseMovedEvents = YES;
    panel.releasedWhenClosed = NO;

    SBPopoverView *pv = [[SBPopoverView alloc] initWithFrame:NSMakeRect(0, 0, w, h)
                                                       state:&st
                                                     windows:_enumeratedWindows
                                               assignedSlots:_slots
                                                     presets:&_presetStore];
    pv.delegate = self;
    panel.contentView = pv;

    _panel = panel;
    _panelBecameKey = NO;
    panel.delegate = self;

    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [NSApp activateIgnoringOtherApps:YES];
    #pragma clang diagnostic pop
    [panel orderFrontRegardless];
    [panel makeKeyAndOrderFront:nil];
    [panel makeFirstResponder:pv];

    [self updateDividerVisibility];

    __weak typeof(self) weakSelf = self;
    _globalClickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)
                                                                 handler:^(NSEvent *e) {
        (void)e;
        [weakSelf autoClosePopover];
    }];
}

- (void)closePopover {
    if (!_panel) return;
    if (_globalClickMonitor) {
        [NSEvent removeMonitor:_globalClickMonitor];
        _globalClickMonitor = nil;
    }
    SBKeyPanel *p = _panel;
    _panel = nil;
    _panelBecameKey = NO;
    p.delegate = nil;
    [p orderOut:nil];
    p.contentView = nil;
    [p close];

    // Release enumerated window list snapshot immediately so no idle AX references linger
    _enumeratedWindows = @[];
    [self updateDividerVisibility];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        malloc_zone_pressure_relief(NULL, 0);
    });
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    (void)notification;
    _panelBecameKey = YES;
}

- (void)windowDidResignKey:(NSNotification *)notification {
    (void)notification;
    if (_panelBecameKey) {
        [self autoClosePopover];
    }
}

// -----------------------------------------------------------------------------
// SBPopoverDelegate
// -----------------------------------------------------------------------------

- (void)popoverDidSelectLayoutType:(SBLayoutType)layoutType {
    if (_config.type == layoutType) return;
    _config = sb_layout_default_config(layoutType, _config.innerGap, _config.outerPadding);
    [self savePreferences];

    // Clear discovered min-size clamps when changing layouts
    for (int i = 0; i < kSBMaxPanes; i++) {
        SBWindowInfo *w = [self slotWindowAt:i];
        if (w) w.knownMinSize = (SBSize){ 0.0, 0.0 };
    }

    NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
    [self refreshWindowsAndPopulateSlotsForScreen:scr forceRefill:NO];

    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidUpdateConfig:(SBLayoutConfig)config isFinal:(BOOL)isFinal {
    _config = config;
    if (isFinal) [self savePreferences];
    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidAssignWindow:(SBWindowInfo *)window toSlot:(int)slotIndex {
    if (slotIndex < 0 || slotIndex >= kSBMaxPanes) return;
    if (!window) {
        _slots[(NSUInteger)slotIndex] = [NSNull null];
    } else {
        // If window is already assigned to another slot, swap cleanly
        for (int i = 0; i < kSBMaxPanes; i++) {
            if (i == slotIndex) continue;
            SBWindowInfo *other = [self slotWindowAt:i];
            if (other && [other isSameWindowAs:window]) {
                _slots[(NSUInteger)i] = _slots[(NSUInteger)slotIndex];
                break;
            }
        }
        _slots[(NSUInteger)slotIndex] = window;
    }

    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidSwapSlot:(int)slotA withSlot:(int)slotB {
    if (slotA < 0 || slotA >= kSBMaxPanes || slotB < 0 || slotB >= kSBMaxPanes || slotA == slotB) return;
    id tmp = _slots[(NSUInteger)slotA];
    _slots[(NSUInteger)slotA] = _slots[(NSUInteger)slotB];
    _slots[(NSUInteger)slotB] = tmp;

    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidApplySplit {
    if (![SBWindowManager isAccessibilityTrusted]) {
        [self popoverDidRequestAccessibilityPrompt];
        return;
    }
    if ([self applyCurrentSplitCaptureUndo:YES raiseWindows:NO]) {
        NSArray<SBWindowInfo *> *assigned = [self activeAssignedWindows];

        // Hide popover visually right away without triggering a bounce back to an unrelated
        // previous app, then transfer activation directly to the split windows back-to-front.
        SBKeyPanel *closingPanel = _panel;
        if (closingPanel) {
            if (_globalClickMonitor) {
                [NSEvent removeMonitor:_globalClickMonitor];
                _globalClickMonitor = nil;
            }
            _panel = nil;
            _panelBecameKey = NO;
            closingPanel.delegate = nil;
            [closingPanel orderOut:nil];
            _enumeratedWindows = @[];
        }

        __weak typeof(self) weakSelf = self;
        [_windowManager raiseWindows:assigned completion:^{
            if (closingPanel) {
                closingPanel.contentView = nil;
                [closingPanel close];
            }
            __strong typeof(weakSelf) s = weakSelf;
            if (s) [s updateDividerVisibility];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{
                malloc_zone_pressure_relief(NULL, 0);
            });
        }];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidEqualize {
    sb_layout_equalize(&_config);
    [self savePreferences];
    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidUndo {
    SBUndoSnapshot snap;
    if (!sb_undo_pop(&_undoStack, &snap)) return;
    [self releaseActiveSplit];
    if ([_windowManager restoreUndoSnapshot:&snap]) {
        [_displayView flashApplied];
    }
    [self refreshPopoverIfOpen];
}

- (void)popoverDidReleaseSplit {
    [self releaseActiveSplit];
}

- (void)popoverDidSaveCustomPreset {
    if (sb_presets_add(&_presetStore, NULL, &_config)) {
        sb_presets_save_file(&_presetStore, _presetsPath.fileSystemRepresentation);
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidApplyCustomPresetId:(uint32_t)presetId {
    for (size_t i = 0; i < _presetStore.count; i++) {
        if (_presetStore.items[i].id == presetId) {
            _config = _presetStore.items[i].config;
            [self savePreferences];
            NSScreen *scr = [SBWindowManager screenForDisplayId:_activeDisplayId] ?: [SBWindowManager activeScreen];
            [self refreshWindowsAndPopulateSlotsForScreen:scr forceRefill:NO];
            if (_splitActive) {
                [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
            } else {
                [self refreshPopoverIfOpen];
            }
            return;
        }
    }
}

- (void)popoverDidDeleteCustomPresetId:(uint32_t)presetId {
    if (sb_presets_delete(&_presetStore, presetId)) {
        sb_presets_save_file(&_presetStore, _presetsPath.fileSystemRepresentation);
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidSetResizeMode:(SBResizeMode)mode {
    _resizeMode = mode;
    _dividerOverlay.resizeMode = mode;
    [self savePreferences];
    [self refreshPopoverIfOpen];
}

- (void)popoverDidSetShowDividers:(BOOL)show {
    _showDividers = show;
    [self savePreferences];
    [self updateDividerVisibility];
    [self refreshPopoverIfOpen];
}

- (void)popoverDidSetInnerGap:(int)gap {
    _config.innerGap = sb_clamp_gap(gap);
    [self savePreferences];
    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidSetOuterPadding:(int)padding {
    _config.outerPadding = sb_clamp_padding(padding);
    [self savePreferences];
    if (_splitActive) {
        [self applyCurrentSplitCaptureUndo:NO raiseWindows:NO];
    } else {
        [self refreshPopoverIfOpen];
    }
}

- (void)popoverDidSetMagneticSnap:(BOOL)enabled {
    _magneticSnap = enabled;
    [self savePreferences];
    [self refreshPopoverIfOpen];
}

- (void)popoverDidRequestAccessibilityPrompt {
    [SBWindowManager requestAccessibilityPrompt];
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    if (url) [[NSWorkspace sharedWorkspace] openURL:url];
    [self refreshPopoverIfOpen];
}

- (void)popoverDidToggleLaunchAtLogin {
    if (@available(macOS 13.0, *)) {
        SMAppService *svc = [SMAppService mainAppService];
        SMAppServiceStatus st = svc.status;
        if (st == SMAppServiceStatusEnabled) {
            [svc unregisterAndReturnError:nil];
        } else if (st == SMAppServiceStatusRequiresApproval) {
            [SMAppService openSystemSettingsLoginItems];
        } else {
            NSError *err = nil;
            if (![svc registerAndReturnError:&err] && svc.status == SMAppServiceStatusRequiresApproval) {
                [SMAppService openSystemSettingsLoginItems];
            }
        }
        [self refreshLaunchAtLoginCache];
        [self refreshPopoverIfOpen];
    }
}

- (void)checkForUpdatesInteractive:(BOOL)interactive {
    if (_updateState == SBUpdateStateChecking) return;
    if (interactive) {
        _updateState = SBUpdateStateChecking;
        [self refreshPopoverIfOpen];
    }
    NSString *curVerStr = [NSString stringWithUTF8String:_versionText];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        char tag[16] = {0};
        bool ok = sb_fetch_latest_version_sync(tag);
        NSString *tagStr = ok ? [NSString stringWithUTF8String:tag] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (ok && tagStr.length > 0) {
                if (sb_is_version_newer(tagStr.UTF8String, curVerStr.UTF8String)) {
                    s->_updateState = SBUpdateStateAvailable;
                    strlcpy(s->_latestVersion, tagStr.UTF8String, sizeof(s->_latestVersion));
                } else {
                    s->_updateState = interactive ? SBUpdateStateUpToDate : SBUpdateStateIdle;
                    s->_latestVersion[0] = '\0';
                }
            } else {
                s->_updateState = interactive ? SBUpdateStateOffline : SBUpdateStateIdle;
            }
            [s refreshPopoverIfOpen];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{
                malloc_zone_pressure_relief(NULL, 0);
            });
        });
    });
}

- (void)popoverDidRequestUpdateAction {
    if (_updateState == SBUpdateStateAvailable) {
        [self closePopover];
        NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:kSBReleasesLatestURL]];
        if (url) [[NSWorkspace sharedWorkspace] openURL:url];
    } else {
        [self checkForUpdatesInteractive:YES];
    }
}

- (void)popoverDidRequestClose {
    NSRunningApplication *prev = _previousFrontmostApp;
    [self closePopover];
    if (prev && !prev.terminated) {
        #pragma clang diagnostic push
        #pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [prev activateWithOptions:NSApplicationActivateIgnoringOtherApps];
        #pragma clang diagnostic pop
    }
}

- (void)popoverDidRequestQuit {
    [self closePopover];
    [_hotKey unregisterAll];
    [_windowManager stopObserving];
    [_dividerOverlay hideAndRelease];
    [NSApp terminate:nil];
}

// -----------------------------------------------------------------------------
// splitbar:// URL Scheme Automation
// -----------------------------------------------------------------------------

- (void)handleGetURLEvent:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)reply {
    (void)reply;
    NSString *urlStr = [[event paramDescriptorForKeyword:keyDirectObject] stringValue];
    if (urlStr.length == 0) return;

    SBURLCommand cmd;
    if (!sb_parse_url_command(urlStr.UTF8String, &cmd)) return;

    switch (cmd.action) {
        case SBURLActionOpen:
            if (!_panel) {
                [self capturePreviousFrontmostApp];
                [self openPopoverAnchoredToMenuBar:YES];
            }
            break;
        case SBURLActionSplit: {
            _config = sb_layout_default_config(cmd.layoutType, _config.innerGap, _config.outerPadding);
            if (cmd.hasCustomRatios) {
                for (int i = 0; i < cmd.ratioCount && i < 3; i++) {
                    _config.ratios[i] = cmd.ratios[i];
                }
            }
            NSScreen *scr = [SBWindowManager activeScreen];
            [self refreshWindowsAndPopulateSlotsForScreen:scr forceRefill:YES];
            [self applyCurrentSplitCaptureUndo:YES raiseWindows:YES];
            break;
        }
        case SBURLActionEqualize:
            [self popoverDidEqualize];
            break;
        case SBURLActionSwap:
            [self rotateActiveSlots];
            break;
        case SBURLActionUndo:
            [self popoverDidUndo];
            break;
        case SBURLActionRelease:
            [self releaseActiveSplit];
            break;
        default:
            break;
    }
}

@end
