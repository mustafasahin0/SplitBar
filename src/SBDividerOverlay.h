#import <AppKit/AppKit.h>
#import "SBEngine.h"

@protocol SBDividerOverlayDelegate <NSObject>
- (void)dividerOverlayDidDragIndex:(int)dividerIndex
                          pointerX:(double)axX
                          pointerY:(double)axY
                           altHeld:(BOOL)altHeld
                         shiftHeld:(BOOL)shiftHeld
                           isFinal:(BOOL)isFinal;
- (void)dividerOverlayDidDoubleClickIndex:(int)dividerIndex;
- (void)dividerOverlayDidRightClickSwapIndex:(int)dividerIndex;
@end

@interface SBDividerOverlayController : NSObject

@property (nonatomic, weak) id<SBDividerOverlayDelegate> delegate;
@property (nonatomic, assign) SBResizeMode resizeMode;
@property (nonatomic, readonly) BOOL isVisible;
@property (nonatomic, readonly) BOOL isDragging;

// Updates or creates floating divider strips for the active split geometry.
- (void)updateWithDividers:(const SBDividerSpec *)dividers
                     count:(int)count
      primaryDisplayHeight:(double)primaryHeight
                   visible:(BOOL)visible;

// Updates live drag feedback (ratio pill + optional outline preview).
- (void)updateDragFeedbackWithPanes:(const SBRect *)panes
                          paneCount:(int)paneCount
                         paneLabels:(NSArray<NSString *> *)paneLabels
                          container:(SBRect)containerAX
               primaryDisplayHeight:(double)primaryHeight
                           badgeText:(NSString *)badgeText
                         pointerAX:(CGPoint)pointerAX
                            snapped:(BOOL)snapped;

- (void)endDragFeedback;
- (void)setVisible:(BOOL)visible;
- (void)hideAndRelease;

@end
