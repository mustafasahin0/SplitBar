#import "SBWindowManager.h"

#include <math.h>
#include <string.h>

@implementation SBWindowInfo

- (void)setAxElement:(AXUIElementRef)axElement {
    if (_axElement == axElement) return;
    if (_axElement) CFRelease(_axElement);
    _axElement = axElement ? (AXUIElementRef)CFRetain(axElement) : NULL;
}

- (void)dealloc {
    if (_axElement) {
        CFRelease(_axElement);
        _axElement = NULL;
    }
}

- (BOOL)isSameWindowAs:(SBWindowInfo *)other {
    if (!other) return NO;
    if (self == other) return YES;
    if (self.cgWindowId != 0 && other.cgWindowId != 0) {
        return (self.cgWindowId == other.cgWindowId);
    }
    if (self.axElement && other.axElement && CFEqual(self.axElement, other.axElement)) {
        return YES;
    }
    return (self.pid == other.pid &&
            [self.windowTitle isEqualToString:other.windowTitle] &&
            fabs(self.frame.x - other.frame.x) < 2.0 &&
            fabs(self.frame.y - other.frame.y) < 2.0);
}

@end

// -----------------------------------------------------------------------------
// AX Helper C Functions
// -----------------------------------------------------------------------------

static BOOL sb_ax_get_point(AXUIElementRef elem, CFStringRef attr, CGPoint *outPt) {
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(elem, attr, &val) != kAXErrorSuccess || !val) return NO;
    BOOL ok = (CFGetTypeID(val) == AXValueGetTypeID() &&
               AXValueGetValue((AXValueRef)val, kAXValueTypeCGPoint, outPt));
    CFRelease(val);
    return ok;
}

static BOOL sb_ax_get_size(AXUIElementRef elem, CFStringRef attr, CGSize *outSz) {
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(elem, attr, &val) != kAXErrorSuccess || !val) return NO;
    BOOL ok = (CFGetTypeID(val) == AXValueGetTypeID() &&
               AXValueGetValue((AXValueRef)val, kAXValueTypeCGSize, outSz));
    CFRelease(val);
    return ok;
}

static AXError sb_ax_set_point(AXUIElementRef elem, CFStringRef attr, CGPoint pt) {
    AXValueRef val = AXValueCreate(kAXValueTypeCGPoint, &pt);
    if (!val) return kAXErrorFailure;
    AXError err = AXUIElementSetAttributeValue(elem, attr, val);
    CFRelease(val);
    return err;
}

static AXError sb_ax_set_size(AXUIElementRef elem, CFStringRef attr, CGSize sz) {
    AXValueRef val = AXValueCreate(kAXValueTypeCGSize, &sz);
    if (!val) return kAXErrorFailure;
    AXError err = AXUIElementSetAttributeValue(elem, attr, val);
    CFRelease(val);
    return err;
}

static BOOL sb_ax_get_bool(AXUIElementRef elem, CFStringRef attr, BOOL *outVal) {
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(elem, attr, &val) != kAXErrorSuccess || !val) return NO;
    BOOL ok = (CFGetTypeID(val) == CFBooleanGetTypeID());
    if (ok && outVal) *outVal = (val == kCFBooleanTrue);
    CFRelease(val);
    return ok;
}

static NSString *sb_ax_copy_string(AXUIElementRef elem, CFStringRef attr) {
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(elem, attr, &val) != kAXErrorSuccess || !val) return nil;
    NSString *res = nil;
    if (CFGetTypeID(val) == CFStringGetTypeID()) {
        res = [(__bridge NSString *)val copy];
    }
    CFRelease(val);
    return res;
}

static BOOL sb_ax_read_frame(AXUIElementRef elem, SBRect *outFrame) {
    if (!elem || !outFrame) return NO;
    CGPoint pt = CGPointZero;
    CGSize sz = CGSizeZero;
    if (!sb_ax_get_point(elem, kAXPositionAttribute, &pt)) return NO;
    if (!sb_ax_get_size(elem, kAXSizeAttribute, &sz)) return NO;
    outFrame->x = pt.x;
    outFrame->y = pt.y;
    outFrame->w = sz.width;
    outFrame->h = sz.height;
    return YES;
}

static BOOL sb_ax_is_resizable_standard_window(AXUIElementRef elem) {
    if (!elem) return NO;

    NSString *role = sb_ax_copy_string(elem, kAXRoleAttribute);
    if (role.length > 0 && ![role isEqualToString:(__bridge NSString *)kAXWindowRole]) return NO;

    NSString *subrole = sb_ax_copy_string(elem, kAXSubroleAttribute);
    if (subrole.length > 0 &&
        ([subrole isEqualToString:(__bridge NSString *)kAXFloatingWindowSubrole] ||
         [subrole isEqualToString:(__bridge NSString *)kAXSystemFloatingWindowSubrole] ||
         [subrole isEqualToString:@"AXSheet"] ||
         [subrole isEqualToString:@"AXDrawer"] ||
         [subrole isEqualToString:@"AXPopover"])) {
        return NO;
    }

    BOOL minimized = NO;
    if (sb_ax_get_bool(elem, kAXMinimizedAttribute, &minimized) && minimized) return NO;

    BOOL fullScreen = NO;
    if (sb_ax_get_bool(elem, CFSTR("AXFullScreen"), &fullScreen) && fullScreen) return NO;

    Boolean posSettable = false;
    Boolean sizeSettable = false;
    AXUIElementIsAttributeSettable(elem, kAXPositionAttribute, &posSettable);
    AXUIElementIsAttributeSettable(elem, kAXSizeAttribute, &sizeSettable);
    return (posSettable && sizeSettable);
}

static BOOL sb_is_ignored_owner(NSString *ownerName, NSString *bundleId) {
    if (bundleId.length > 0) {
        if ([bundleId isEqualToString:@"com.apple.dock"] ||
            [bundleId isEqualToString:@"com.apple.WindowManager"] ||
            [bundleId isEqualToString:@"com.apple.controlcenter"] ||
            [bundleId isEqualToString:@"com.apple.notificationcenterui"] ||
            [bundleId isEqualToString:@"com.apple.Spotlight"] ||
            [bundleId isEqualToString:@"com.apple.SystemUIServer"]) {
            return YES;
        }
    }
    if (ownerName.length > 0) {
        if ([ownerName isEqualToString:@"Window Server"] ||
            [ownerName isEqualToString:@"Dock"] ||
            [ownerName isEqualToString:@"Control Center"] ||
            [ownerName isEqualToString:@"Notification Center"] ||
            [ownerName isEqualToString:@"Spotlight"]) {
            return YES;
        }
    }
    return NO;
}

// -----------------------------------------------------------------------------
// Active Split AXObserver Trampoline
// -----------------------------------------------------------------------------

typedef struct {
    pid_t          pid;
    AXObserverRef  observer;
} SBObservedApp;

@interface SBWindowManager ()
- (void)handleObservedNotification:(CFStringRef)notification element:(AXUIElementRef)element;
@end

static void sb_ax_observer_cb(AXObserverRef observer,
                              AXUIElementRef element,
                              CFStringRef notification,
                              void *refcon) {
    (void)observer;
    if (!refcon || !element) return;
    SBWindowManager *mgr = (__bridge SBWindowManager *)refcon;
    [mgr handleObservedNotification:notification element:element];
}

@implementation SBWindowManager {
    SBObservedApp _observers[kSBMaxPanes];
    int           _observerCount;
    uint64_t      _raiseToken;
    void        (^_onInvalidated)(pid_t pid, AXUIElementRef element);
}

- (void)dealloc {
    [self stopObserving];
}

+ (BOOL)isAccessibilityTrusted {
    return AXIsProcessTrusted() ? YES : NO;
}

+ (BOOL)requestAccessibilityPrompt {
    NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES };
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? YES : NO;
}

+ (double)primaryDisplayHeight {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (screens.count == 0) return 900.0;
    return screens.firstObject.frame.size.height;
}

+ (uint32_t)displayIdForScreen:(NSScreen *)screen {
    if (!screen) return 0;
    NSNumber *num = screen.deviceDescription[@"NSScreenNumber"];
    return num ? num.unsignedIntValue : 0;
}

+ (NSScreen *)screenForDisplayId:(uint32_t)displayId {
    if (displayId == 0) return [NSScreen mainScreen];
    for (NSScreen *s in [NSScreen screens]) {
        if ([self displayIdForScreen:s] == displayId) return s;
    }
    return [NSScreen mainScreen];
}

+ (NSScreen *)activeScreen {
    NSPoint mouse = [NSEvent mouseLocation];
    for (NSScreen *s in [NSScreen screens]) {
        if (NSPointInRect(mouse, s.frame)) return s;
    }
    return [NSScreen mainScreen] ?: [NSScreen screens].firstObject;
}

+ (SBRect)visibleAXFrameForScreen:(NSScreen *)screen {
    if (!screen) screen = [self activeScreen];
    NSRect vf = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 875);
    SBRect cocoa = { vf.origin.x, vf.origin.y, vf.size.width, vf.size.height };
    return sb_cocoa_to_ax_rect(cocoa, [self primaryDisplayHeight]);
}

+ (NSString *)displayLabelForScreen:(NSScreen *)screen {
    if (!screen) return @"Display";
    if (@available(macOS 10.15, *)) {
        NSString *name = screen.localizedName;
        if (name.length > 0) return name;
    }
    NSUInteger idx = [[NSScreen screens] indexOfObject:screen];
    return (idx == NSNotFound) ? @"Display" : [NSString stringWithFormat:@"Display %lu", (unsigned long)(idx + 1)];
}

- (NSArray<SBWindowInfo *> *)enumerateWindowsOnScreen:(NSScreen *)targetScreen {
    NSArray<NSScreen *> *allScreens = [NSScreen screens];
    if (!targetScreen) targetScreen = [SBWindowManager activeScreen];
    uint32_t targetDisplayId = [SBWindowManager displayIdForScreen:targetScreen];
    double primaryH = [SBWindowManager primaryDisplayHeight];
    pid_t selfPid = [NSRunningApplication currentApplication].processIdentifier;

    // Precompute Quartz display rects for display ownership assignment
    NSUInteger screenCount = allScreens.count;
    SBRect screenAXRects[16];
    uint32_t screenIds[16];
    NSUInteger cappedScreens = MIN(screenCount, (NSUInteger)16);
    for (NSUInteger i = 0; i < cappedScreens; i++) {
        NSRect f = allScreens[i].frame;
        screenAXRects[i] = sb_cocoa_to_ax_rect((SBRect){ f.origin.x, f.origin.y, f.size.width, f.size.height }, primaryH);
        screenIds[i] = [SBWindowManager displayIdForScreen:allScreens[i]];
    }

    CFArrayRef cgList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
                                                   kCGNullWindowID);
    if (!cgList) return @[];

    BOOL trusted = [SBWindowManager isAccessibilityTrusted];

    // Cache per-PID AX windows + consumed flags to avoid redundant IPC calls
    NSMutableDictionary<NSNumber *, NSMutableArray *> *axByPid = [NSMutableDictionary dictionary];
    NSMutableArray<SBWindowInfo *> *results = [NSMutableArray array];

    CFIndex count = CFArrayGetCount(cgList);
    for (CFIndex i = 0; i < count; i++) {
        NSDictionary *dict = (__bridge NSDictionary *)CFArrayGetValueAtIndex(cgList, i);
        if (![dict isKindOfClass:[NSDictionary class]]) continue;

        NSInteger layer = [dict[(__bridge id)kCGWindowLayer] integerValue];
        if (layer != 0) continue;

        double alpha = [dict[(__bridge id)kCGWindowAlpha] doubleValue];
        if (alpha <= 0.01) continue;

        pid_t pid = (pid_t)[dict[(__bridge id)kCGWindowOwnerPID] intValue];
        if (pid <= 0 || pid == selfPid) continue;

        CGRect cgBounds = CGRectZero;
        CFDictionaryRef bDict = (__bridge CFDictionaryRef)dict[(__bridge id)kCGWindowBounds];
        if (!bDict || !CGRectMakeWithDictionaryRepresentation(bDict, &cgBounds)) continue;
        if (cgBounds.size.width < 100.0 || cgBounds.size.height < 80.0) continue;

        SBRect winRect = { cgBounds.origin.x, cgBounds.origin.y, cgBounds.size.width, cgBounds.size.height };

        // Determine owning display by largest intersection area
        uint32_t ownerDisplayId = targetDisplayId;
        double bestArea = 0.0;
        for (NSUInteger s = 0; s < cappedScreens; s++) {
            double area = sb_rect_intersection_area(winRect, screenAXRects[s]);
            if (area > bestArea) {
                bestArea = area;
                ownerDisplayId = screenIds[s];
            }
        }
        if (bestArea <= 0.0) continue;
        if (targetDisplayId != 0 && ownerDisplayId != targetDisplayId) continue;

        NSRunningApplication *runApp = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (runApp && runApp.activationPolicy != NSApplicationActivationPolicyRegular) continue;

        NSString *ownerName = runApp.localizedName ?: dict[(__bridge id)kCGWindowOwnerName] ?: @"App";
        NSString *bundleId = runApp.bundleIdentifier ?: @"";
        if (sb_is_ignored_owner(ownerName, bundleId)) continue;

        uint32_t cgWinId = [dict[(__bridge id)kCGWindowNumber] unsignedIntValue];

        AXUIElementRef matchedAX = NULL;
        NSString *axTitle = nil;

        if (trusted) {
            NSNumber *pidKey = @(pid);
            NSMutableArray *pool = axByPid[pidKey];
            if (!pool) {
                pool = [NSMutableArray array];
                AXUIElementRef appElem = AXUIElementCreateApplication(pid);
                if (appElem) {
                    CFTypeRef winsRef = NULL;
                    if (AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute, &winsRef) == kAXErrorSuccess && winsRef) {
                        if (CFGetTypeID(winsRef) == CFArrayGetTypeID()) {
                            CFArrayRef arr = (CFArrayRef)winsRef;
                            CFIndex wc = CFArrayGetCount(arr);
                            for (CFIndex w = 0; w < wc; w++) {
                                AXUIElementRef we = (AXUIElementRef)CFArrayGetValueAtIndex(arr, w);
                                if (sb_ax_is_resizable_standard_window(we)) {
                                    [pool addObject:(__bridge id)we];
                                }
                            }
                        }
                        CFRelease(winsRef);
                    }
                    // Fallback to focused/main window if kAXWindowsAttribute omitted it
                    if (pool.count == 0) {
                        CFTypeRef fw = NULL;
                        if (AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute, &fw) == kAXErrorSuccess && fw) {
                            if (CFGetTypeID(fw) == AXUIElementGetTypeID() && sb_ax_is_resizable_standard_window((AXUIElementRef)fw)) {
                                [pool addObject:(__bridge id)fw];
                            }
                            CFRelease(fw);
                        }
                    }
                    CFRelease(appElem);
                }
                axByPid[pidKey] = pool;
            }

            // Match by tight frame equality first, then fallback to first unmatched window of this PID
            NSUInteger bestIdx = NSNotFound;
            double bestDist = 1e9;
            for (NSUInteger k = 0; k < pool.count; k++) {
                AXUIElementRef cand = (__bridge AXUIElementRef)pool[k];
                SBRect ar;
                if (sb_ax_read_frame(cand, &ar)) {
                    double dist = fabs(ar.x - winRect.x) + fabs(ar.y - winRect.y) +
                                  fabs(ar.w - winRect.w) + fabs(ar.h - winRect.h);
                    if (dist < bestDist) {
                        bestDist = dist;
                        bestIdx = k;
                    }
                }
            }
            if (bestIdx != NSNotFound && bestDist <= 24.0) {
                matchedAX = (__bridge AXUIElementRef)pool[bestIdx];
                CFRetain(matchedAX);
                [pool removeObjectAtIndex:bestIdx];
            } else if (pool.count > 0) {
                matchedAX = (__bridge AXUIElementRef)pool[0];
                CFRetain(matchedAX);
                [pool removeObjectAtIndex:0];
            }

            if (!matchedAX) {
                // Skip non-resizable utility/overlay windows when Accessibility is active
                continue;
            }
            axTitle = sb_ax_copy_string(matchedAX, kAXTitleAttribute);
        }

        SBWindowInfo *info = [[SBWindowInfo alloc] init];
        info.pid = pid;
        info.cgWindowId = cgWinId;
        info.displayId = ownerDisplayId;
        info.appName = ownerName;
        info.bundleId = bundleId;
        info.windowTitle = (axTitle.length > 0) ? axTitle : ownerName;
        info.frame = winRect;
        if (matchedAX) {
            info.axElement = matchedAX;
            CFRelease(matchedAX);
        }
        [results addObject:info];
    }

    CFRelease(cgList);
    return results;
}

- (BOOL)readCurrentFrameForWindow:(SBWindowInfo *)win outFrame:(SBRect *)outFrame {
    if (!win || !win.axElement || !outFrame) return NO;
    if (sb_ax_read_frame(win.axElement, outFrame)) {
        win.frame = *outFrame;
        return YES;
    }
    return NO;
}

- (BOOL)applyFrame:(SBRect)targetFrame
          toWindow:(SBWindowInfo *)win
    actualFrameOut:(SBRect *)outActual
          errorOut:(AXError *)outError {
    if (outError) *outError = kAXErrorSuccess;
    if (![SBWindowManager isAccessibilityTrusted]) {
        if (outError) *outError = kAXErrorAPIDisabled;
        return NO;
    }
    if (!win || !win.axElement) {
        if (outError) *outError = kAXErrorInvalidUIElement;
        return NO;
    }

    AXUIElementRef elem = win.axElement;
    AXUIElementRef appElem = AXUIElementCreateApplication(win.pid);
    BOOL hadEnhancedUI = NO;
    if (appElem) {
        BOOL enh = NO;
        if (sb_ax_get_bool(appElem, CFSTR("AXEnhancedUserInterface"), &enh) && enh) {
            hadEnhancedUI = YES;
            AXUIElementSetAttributeValue(appElem, CFSTR("AXEnhancedUserInterface"), kCFBooleanFalse);
        }
    }

    SBRect prevFrame = win.frame;
    sb_ax_read_frame(elem, &prevFrame);

    CGSize reqSize = CGSizeMake(round(targetFrame.w), round(targetFrame.h));
    CGPoint reqPos = CGPointMake(round(targetFrame.x), round(targetFrame.y));

    // Robust macOS AX placement sequence:
    // 1. Shrink/size first so moving right/down is not clamped by screen edge
    // 2. Move to target origin
    // 3. Re-apply target size in case step 1 was clamped at the previous origin
    // 4. Re-apply target position if step 2 was clamped before step 3 finished shrinking
    AXError errSz1 = sb_ax_set_size(elem, kAXSizeAttribute, reqSize);
    AXError errPos = sb_ax_set_point(elem, kAXPositionAttribute, reqPos);
    AXError errSz2 = sb_ax_set_size(elem, kAXSizeAttribute, reqSize);

    SBRect actual = targetFrame;
    if (sb_ax_read_frame(elem, &actual)) {
        if (fabs(actual.x - reqPos.x) > 2.0 || fabs(actual.y - reqPos.y) > 2.0) {
            AXError errPos2 = sb_ax_set_point(elem, kAXPositionAttribute, reqPos);
            if (errPos2 == kAXErrorSuccess) errPos = kAXErrorSuccess;
            sb_ax_set_size(elem, kAXSizeAttribute, reqSize);
            sb_ax_read_frame(elem, &actual);
        }
    }

    if (appElem) {
        if (hadEnhancedUI) {
            AXUIElementSetAttributeValue(appElem, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
        }
        CFRelease(appElem);
    }

    BOOL ok = (errPos == kAXErrorSuccess && (errSz1 == kAXErrorSuccess || errSz2 == kAXErrorSuccess));
    if (outError) {
        *outError = (errPos != kAXErrorSuccess) ? errPos : ((errSz2 != kAXErrorSuccess) ? errSz2 : errSz1);
    }

    win.frame = actual;

    // Only record a real app minimum size if AX succeeded and the window actually responded
    if (ok) {
        BOOL movedOrResized = (fabs(actual.x - prevFrame.x) > 2.0 || fabs(actual.y - prevFrame.y) > 2.0 ||
                               fabs(actual.w - prevFrame.w) > 2.0 || fabs(actual.h - prevFrame.h) > 2.0);
        if (movedOrResized) {
            SBSize minSz = win.knownMinSize;
            if (actual.w > reqSize.width + 8.0 && actual.w < 900.0 && actual.w < prevFrame.w - 4.0) {
                if (actual.w > minSz.w) minSz.w = actual.w;
            }
            if (actual.h > reqSize.height + 8.0 && actual.h < 700.0 && actual.h < prevFrame.h - 4.0) {
                if (actual.h > minSz.h) minSz.h = actual.h;
            }
            win.knownMinSize = minSz;
        }
    }

    if (outActual) *outActual = actual;
    return ok;
}

- (void)raiseSingleWindow:(SBWindowInfo *)w {
    if (!w) return;
    if (w.axElement) {
        BOOL minimized = NO;
        if (sb_ax_get_bool(w.axElement, kAXMinimizedAttribute, &minimized) && minimized) {
            AXUIElementSetAttributeValue(w.axElement, kAXMinimizedAttribute, kCFBooleanFalse);
        }
        AXUIElementSetAttributeValue(w.axElement, kAXMainAttribute, kCFBooleanTrue);
        AXUIElementPerformAction(w.axElement, kAXRaiseAction);
    }

    // Direct Accessibility frontmost IPC works reliably even when SplitBar is not frontmost
    AXUIElementRef appElem = AXUIElementCreateApplication(w.pid);
    if (appElem) {
        AXUIElementSetAttributeValue(appElem, kAXFrontmostAttribute, kCFBooleanTrue);
        CFRelease(appElem);
    }

    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:w.pid];
    if (app && !app.terminated) {
        if (@available(macOS 14.0, *)) {
            [NSApp yieldActivationToApplication:app];
        }
        #pragma clang diagnostic push
        #pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [app activateWithOptions:NSApplicationActivateIgnoringOtherApps];
        #pragma clang diagnostic pop
    }
    if (w.axElement) {
        AXUIElementPerformAction(w.axElement, kAXRaiseAction);
    }
}

- (void)raiseWindows:(NSArray<SBWindowInfo *> *)windows completion:(void (^)(void))completion {
    uint64_t token = ++_raiseToken;
    if (windows.count == 0) {
        if (completion) completion();
        return;
    }

    // Raise back-to-front starting immediately at t=0ms with 90ms stagger so WindowServer
    // commits each app above any unrelated windows without bouncing activation back.
    NSArray<SBWindowInfo *> *ordered = [windows copy];
    NSInteger total = (NSInteger)ordered.count;
    const int64_t stepMs = 90;

    for (NSInteger step = 0; step < total; step++) {
        NSInteger idx = total - 1 - step;
        SBWindowInfo *w = ordered[(NSUInteger)idx];
        int64_t delayMs = step * stepMs;
        if (delayMs == 0) {
            [self raiseSingleWindow:w];
        } else {
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayMs * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s || s->_raiseToken != token) return;
                [s raiseSingleWindow:w];
            });
        }
    }

    if (completion) {
        int64_t doneMs = (total - 1) * stepMs + 80;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, doneMs * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || s->_raiseToken != token) return;
            completion();
        });
    }
}

- (BOOL)restoreUndoSnapshot:(const SBUndoSnapshot *)snapshot {
    if (!snapshot || snapshot->count <= 0 || ![SBWindowManager isAccessibilityTrusted]) return NO;

    NSScreen *scr = [SBWindowManager screenForDisplayId:snapshot->displayId];
    NSArray<SBWindowInfo *> *wins = [self enumerateWindowsOnScreen:scr];

    int restored = 0;
    for (int i = 0; i < snapshot->count; i++) {
        const SBUndoWindowEntry *e = &snapshot->entries[i];
        SBWindowInfo *match = nil;
        for (SBWindowInfo *w in wins) {
            if (w.cgWindowId == e->cgWindowId && w.pid == e->pid) {
                match = w;
                break;
            }
        }
        if (!match) {
            for (SBWindowInfo *w in wins) {
                if (w.pid == e->pid) {
                    match = w;
                    break;
                }
            }
        }
        if (match && [self applyFrame:e->frame toWindow:match actualFrameOut:NULL errorOut:NULL]) {
            restored++;
        }
    }
    return (restored > 0);
}

// -----------------------------------------------------------------------------
// Active Split AXObserver (Event-Driven, Zero Idle CPU)
// -----------------------------------------------------------------------------

- (void)observeWindows:(NSArray<SBWindowInfo *> *)windows
         onInvalidated:(void (^)(pid_t pid, AXUIElementRef element))handler {
    [self stopObserving];
    if (windows.count == 0 || ![SBWindowManager isAccessibilityTrusted]) return;
    _onInvalidated = [handler copy];

    for (SBWindowInfo *w in windows) {
        if (!w || !w.axElement) continue;

        AXObserverRef obs = NULL;
        for (int i = 0; i < _observerCount; i++) {
            if (_observers[i].pid == w.pid) {
                obs = _observers[i].observer;
                break;
            }
        }
        if (!obs && _observerCount < kSBMaxPanes) {
            if (AXObserverCreate(w.pid, sb_ax_observer_cb, &obs) == kAXErrorSuccess && obs) {
                CFRunLoopAddSource(CFRunLoopGetMain(),
                                   AXObserverGetRunLoopSource(obs),
                                   kCFRunLoopDefaultMode);
                _observers[_observerCount].pid = w.pid;
                _observers[_observerCount].observer = obs;
                _observerCount++;
            }
        }
        if (obs) {
            AXObserverAddNotification(obs, w.axElement, kAXUIElementDestroyedNotification, (__bridge void *)self);
            AXObserverAddNotification(obs, w.axElement, kAXWindowMiniaturizedNotification, (__bridge void *)self);
        }
    }
}

- (void)handleObservedNotification:(CFStringRef)notification element:(AXUIElementRef)element {
    (void)notification;
    if (!_onInvalidated || !element) return;
    pid_t pid = 0;
    AXUIElementGetPid(element, &pid);
    _onInvalidated(pid, element);
}

- (void)stopObserving {
    for (int i = 0; i < _observerCount; i++) {
        AXObserverRef obs = _observers[i].observer;
        if (obs) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(),
                                  AXObserverGetRunLoopSource(obs),
                                  kCFRunLoopDefaultMode);
            CFRelease(obs);
            _observers[i].observer = NULL;
            _observers[i].pid = 0;
        }
    }
    _observerCount = 0;
    _onInvalidated = nil;
}

@end
