#pragma once
#import "ChromiumBridge.h"
#import "Wire.h"

typedef void (^ATResult)(id value, NSError *error);
@protocol ATTabSink <NSObject>
- (void)atReceive:(NSString *)op body:(NSDictionary *)body;
- (void)atDisconnected;
@optional
- (void)atFrame:(xpc_object_t)message done:(void (^)(void))completion;
@end

@interface ATSession : NSObject
+ (ATSession *)current;
+ (ATSession *)connect;
@property(nonatomic,readonly) BOOL shuttingDown;
@property(nonatomic,readonly) BOOL ready;
@property(nonatomic,readonly) NSString *version;
- (void)attach:(id<ATTabSink>)sink identifier:(NSString *)tab;
- (void)detach:(NSString *)tab;
- (BOOL)send:(NSString *)operation tab:(NSString *)tab body:(NSDictionary *)body;
- (void)request:(NSString *)operation tab:(NSString *)tab body:(NSDictionary *)body completion:(ATResult)completion;
- (void)shutdown:(void (^)(BOOL))completion;
#if ATLAS_ISOLATION_TEST
- (pid_t)testHostPID;
#endif
@end

static inline NSError *ATError(NSString *message) {
  return [NSError errorWithDomain:@"Atlas.ChromiumService" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
