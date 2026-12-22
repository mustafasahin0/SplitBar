#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import "SBEngine.h"

@interface SBWindowInfo : NSObject

@property (nonatomic, assign) pid_t          pid;
@property (nonatomic, assign) uint32_t       cgWindowId;
@property (nonatomic, assign) uint32_t       displayId;
@property (nonatomic, copy)   NSString      *appName;
@property (nonatomic, copy)   NSString      *bundleId;
@property (nonatomic, copy)   NSString      *windowTitle;
@property (nonatomic, assign) SBRect         frame;         // Quartz top-left coordinates
@property (nonatomic, assign) SBSize         knownMinSize;  // Discovered app minimum clamp
@property (nonatomic, assign) AXUIElementRef axElement;     // Retained while SBWindowInfo lives

- (BOOL)isSameWindowAs:(SBWindowInfo *)other;

@end

@interface SBWindowManager : NSObject

+ (BOOL)isAccessibilityTrusted;
+ (BOOL)requestAccessibilityPrompt;

+ (double)primaryDisplayHeight;
+ (uint32_t)displayIdForScreen:(NSScreen *)screen;
+ (NSScreen *)screenForDisplayId:(uint32_t)displayId;
+ (NSScreen *)activeScreen;
+ (SBRect)visibleAXFrameForScreen:(NSScreen *)screen;
+ (NSString *)displayLabelForScreen:(NSScreen *)screen;

- (NSArray<SBWindowInfo *> *)enumerateWindowsOnScreen:(NSScreen *)screen;
- (BOOL)readCurrentFrameForWindow:(SBWindowInfo *)win outFrame:(SBRect *)outFrame;
- (BOOL)applyFrame:(SBRect)targetFrame
          toWindow:(SBWindowInfo *)win
    actualFrameOut:(SBRect *)outActual
          errorOut:(AXError *)outError;
- (void)raiseWindows:(NSArray<SBWindowInfo *> *)windows completion:(void (^)(void))completion;
- (BOOL)restoreUndoSnapshot:(const SBUndoSnapshot *)snapshot;

// Event-driven active split window lifecycle observer (0.0% idle CPU)
- (void)observeWindows:(NSArray<SBWindowInfo *> *)windows
         onInvalidated:(void (^)(pid_t pid, AXUIElementRef element))handler;
- (void)stopObserving;

@end
