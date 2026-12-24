#pragma once
#import <AppKit/AppKit.h>
#import "Wire.h"

@interface ATFramePresenter : NSObject
- (instancetype)initWithParent:(CALayer *)parent;
- (void)layout:(CGRect)bounds;
- (void)consume:(xpc_object_t)message completion:(void (^)(void))completion;
- (void)hidePopup;
- (void)reset;
@end
