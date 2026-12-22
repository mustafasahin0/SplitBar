#import <Foundation/Foundation.h>

typedef NS_ENUM(UInt32, SBHotKeyAction) {
    SBHotKeyTogglePopover = 1,
    SBHotKeySplit2        = 2,
    SBHotKeySplit3        = 3,
    SBHotKeySplit4        = 4,
    SBHotKeyNudgeLeft     = 5,
    SBHotKeyNudgeRight    = 6,
    SBHotKeyNudgeUp       = 7,
    SBHotKeyNudgeDown     = 8,
    SBHotKeyEqualize      = 9,
    SBHotKeySwap          = 10,
    SBHotKeyUndo          = 11,
    SBHotKeyRelease       = 12
};

@interface SBHotKey : NSObject

@property (nonatomic, copy) void (^onAction)(SBHotKeyAction action);
@property (nonatomic, readonly) BOOL isRegistered;

- (BOOL)registerAllHotKeys;
- (void)unregisterAll;

@end
