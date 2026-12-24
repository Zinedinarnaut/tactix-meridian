#pragma once
#import "Session.h"
#ifdef ATLAS_ISOLATION_TEST
// Injectable picker destinations for generated files in the test executable.
extern NSDictionary *(^ATFixtureChoice)(NSString *, NSDictionary *);
#endif
@interface ATPrompts : NSObject
- (instancetype)initWithView:(NSView *)view session:(ATSession *)session tab:(NSString *)tab;
- (void)receive:(NSString *)operation body:(NSDictionary *)body;
- (void)cancel;
@end
