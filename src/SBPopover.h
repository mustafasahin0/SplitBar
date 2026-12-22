#import <AppKit/AppKit.h>
#import "SBEngine.h"
#import "SBWindowManager.h"

typedef struct {
    SBLayoutConfig     config;
    BOOL               splitActive;
    BOOL               canUndo;
    BOOL               accessibilityTrusted;
    BOOL               showDividers;
    SBResizeMode       resizeMode;
    BOOL               magneticSnap;
    BOOL               launchAtLoginAvailable;
    BOOL               launchAtLoginEnabled;
    BOOL               launchAtLoginRequiresApproval;
    SBUpdateCheckState updateState;
    char               displayLabel[48];
    char               statusBanner[96];
    char               versionText[16];
    char               latestVersion[16];
} SBPopoverState;

@protocol SBPopoverDelegate <NSObject>
- (void)popoverDidSelectLayoutType:(SBLayoutType)layoutType;
- (void)popoverDidUpdateConfig:(SBLayoutConfig)config isFinal:(BOOL)isFinal;
- (void)popoverDidAssignWindow:(SBWindowInfo *)window toSlot:(int)slotIndex;
- (void)popoverDidSwapSlot:(int)slotA withSlot:(int)slotB;
- (void)popoverDidApplySplit;
- (void)popoverDidEqualize;
- (void)popoverDidUndo;
- (void)popoverDidReleaseSplit;
- (void)popoverDidSaveCustomPreset;
- (void)popoverDidApplyCustomPresetId:(uint32_t)presetId;
- (void)popoverDidDeleteCustomPresetId:(uint32_t)presetId;
- (void)popoverDidSetResizeMode:(SBResizeMode)mode;
- (void)popoverDidSetShowDividers:(BOOL)show;
- (void)popoverDidSetInnerGap:(int)gap;
- (void)popoverDidSetOuterPadding:(int)padding;
- (void)popoverDidSetMagneticSnap:(BOOL)enabled;
- (void)popoverDidRequestAccessibilityPrompt;
- (void)popoverDidToggleLaunchAtLogin;
- (void)popoverDidRequestUpdateAction;
- (void)popoverDidRequestClose;
- (void)popoverDidRequestQuit;
@end

@interface SBKeyPanel : NSPanel
@end

@interface SBPopoverView : NSView

@property (nonatomic, weak) id<SBPopoverDelegate> delegate;

+ (CGFloat)popoverWidth;
+ (CGFloat)popoverHeightForBanner:(BOOL)showBanner savedCount:(size_t)savedCount;

- (instancetype)initWithFrame:(NSRect)frame
                        state:(const SBPopoverState *)state
                      windows:(NSArray<SBWindowInfo *> *)windows
                assignedSlots:(NSArray *)assignedSlots
                      presets:(const SBCustomPresetStore *)presets;

- (void)reloadWithState:(const SBPopoverState *)state
                windows:(NSArray<SBWindowInfo *> *)windows
          assignedSlots:(NSArray *)assignedSlots
                presets:(const SBCustomPresetStore *)presets;

// Used by scripts/make_preview.m to render an authentic Retina snapshot
- (CGImageRef)renderSnapshotWithScale:(CGFloat)scale dark:(BOOL)isDark;

@end
