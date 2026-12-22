#import <AppKit/AppKit.h>
#import "SBEngine.h"

@interface SBStatusDisplayView : NSView

- (void)setActiveSplit:(BOOL)active layoutType:(SBLayoutType)layoutType;
- (void)flashApplied;

@end
