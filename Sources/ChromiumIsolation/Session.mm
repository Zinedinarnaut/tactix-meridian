#import "Session.h"

// All state transitions happen on the app's main queue. An interrupted XPC
// connection is discarded, never resumed. Old callbacks and frame acks cannot
// race a replacement host into operating on the same tab.
static ATSession *active;
static uint16_t meshPort = 0;
static NSString *const ATDisconnected = @"The browser process stopped. Reload to open the page again.";
@interface ATRequest : NSObject
@property(nonatomic,copy) NSString *tab;
@property(nonatomic,copy) ATResult finish;
@end
@implementation ATRequest
@end

@implementation ATSession {
  xpc_connection_t _connection;
  NSMapTable<NSString *,id<ATTabSink>> *_views;
  NSMutableDictionary<NSString *,ATRequest *> *_requests;
  NSMutableArray *_quitCallbacks;
  BOOL _ended;
}
+ (ATSession *)current { return active; }
+ (ATSession *)connect {
  NSAssert(NSThread.isMainThread, @"The browser session belongs to the main thread");
  if (active) return active.shuttingDown ? nil : active;
  active = [[self alloc] init];
  return active;
}
- (instancetype)init {
  if (!(self = [super init])) return nil;
  _views = [NSMapTable strongToWeakObjectsMapTable];
  _requests = [NSMutableDictionary dictionary];
  _quitCallbacks = [NSMutableArray array];
  NSString *name = [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".host"];
  NSURL *bundle = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/XPCServices/AtlasHost.xpc"];
  if (!name || ![[NSBundle bundleWithURL:bundle].bundleIdentifier isEqual:name]) return nil;
  _connection = xpc_connection_create(name.UTF8String,dispatch_get_main_queue());
  BOOL verified = ATRequirePeer(_connection,bundle);
  __weak ATSession *weakSelf = self;
  xpc_connection_set_event_handler(_connection,^(xpc_object_t message){
    @autoreleasepool {
      ATSession *session = weakSelf;
      if (session && session == active) [session receive:message];
    }
  });
  if (!verified) {
    xpc_connection_cancel(_connection);
    xpc_connection_resume(_connection);
    return nil;
  }
  xpc_connection_resume(_connection);
  NSNumber *gpu = [NSUserDefaults.standardUserDefaults objectForKey:@"Atlas.hardwareAcceleration"] ?: @YES;
  ATSend(_connection,@"start",nil,@{@"gpu":gpu,@"meshPort":@(meshPort)});
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{
    ATSession *session = weakSelf;
    if (session && !session.ready && !session.shuttingDown) [session end:NO];
  });
  return self;
}
- (void)attach:(id<ATTabSink>)sink identifier:(NSString *)tab {
  if (!_ended && !_shuttingDown) [_views setObject:sink forKey:tab];
}
- (void)detach:(NSString *)tab {
  [_views removeObjectForKey:tab];
  for (NSString *key in _requests.allKeys) {
    ATRequest *request = _requests[key];
    if ([request.tab isEqual:tab]) {
      [_requests removeObjectForKey:key];
      request.finish(nil,ATError(@"The tab was closed."));
    }
  }
}
- (BOOL)send:(NSString *)operation tab:(NSString *)tab body:(NSDictionary *)body {
  return !_ended && !_shuttingDown && ATSend(_connection,operation,tab,body);
}
- (void)request:(NSString *)operation tab:(NSString *)tab body:(NSDictionary *)body completion:(ATResult)completion {
  NSString *key = NSUUID.UUID.UUIDString;
  NSMutableDictionary *fields = [body mutableCopy] ?: [NSMutableDictionary dictionary];
  fields[@"request"] = key;
  if (_requests.count >= 256 || ![self send:operation tab:tab body:fields]) {
    completion(nil,ATError(@"The browser couldn’t accept this request.")); return;
  }
  ATRequest *request = [ATRequest new];
  request.tab = tab; request.finish = completion;
  _requests[key] = request;
  __weak ATSession *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{
    ATSession *session = weakSelf;
    if (!session) return;
    ATRequest *pending = session->_requests[key];
    if (!pending) return;
    [session->_requests removeObjectForKey:key];
    pending.finish(nil,ATError(@"The browser didn’t respond in time."));
  });
}
- (void)receive:(xpc_object_t)message {
  if (_ended) return;
  if (xpc_get_type(message)==XPC_TYPE_ERROR) { [self end:NO]; return; }
  NSDictionary *body = ATPayload(message);
  if (!body) return;
  NSString *op = ATKey(message,"operation"), *tab = ATKey(message,"tab");
  if ([op isEqual:@"ready"]) {
    if (![body[@"ok"] boolValue]) { [self end:NO]; return; }
    _version = ATString(body[@"version"]);
    _ready = YES;
    return;
  }
  if ([op isEqual:@"shutdown"]) { [self end:_shuttingDown && [body[@"clean"] boolValue]]; return; }
  if (!ATIdentifier(tab)) return;
  id<ATTabSink> target = [_views objectForKey:tab];
  if ([op isEqual:@"result"]) {
    NSString *key = ATString(body[@"request"]);
    ATRequest *request = _requests[key];
    if (!request || ![request.tab isEqual:tab]) return;
    [_requests removeObjectForKey:key];
    request.finish(body[@"value"],body[@"error"] ? ATError(ATString(body[@"error"])) : nil);
    return;
  }
  if ([op isEqual:@"frame"]) {
    uint64_t sequence = xpc_dictionary_get_uint64(message,"sequence");
    xpc_connection_t peer = _connection;
    void (^ack)(void) = ^{
      auto reply = ATMessage(@"ack",tab,nil);
      xpc_dictionary_set_uint64(reply,"sequence",sequence);
      xpc_connection_send_message(peer,reply);
    };
    if (!_shuttingDown && [target respondsToSelector:@selector(atFrame:done:)]) [target atFrame:message done:ack];
    else ack();
    return;
  }
  if (_shuttingDown) return;
  if (target) [target atReceive:op body:body];
  else if ([op isEqual:@"popup"] && ATIdentifier(ATString(body[@"child"])))
    [self send:@"close" tab:body[@"child"] body:nil];
}
- (void)end:(BOOL)clean {
  if (_ended) return;
  _ended = YES;
  _ready = NO;
  xpc_connection_cancel(_connection);
  NSArray *views = _views.objectEnumerator.allObjects;
  NSArray *pending = _requests.allValues;
  NSArray *callbacks = [_quitCallbacks copy];
  [_views removeAllObjects];
  [_requests removeAllObjects];
  [_quitCallbacks removeAllObjects];
  if (active == self) active = nil;
  if (!clean) for (id<ATTabSink> view in views) [view atDisconnected];
  for (ATRequest *request in pending) request.finish(nil,ATError(ATDisconnected));
  for (void (^callback)(BOOL) in callbacks) callback(clean);
}
- (void)shutdown:(void (^)(BOOL))completion {
  if (_ended) { completion(NO); return; }
  [_quitCallbacks addObject:[completion copy]];
  if (_shuttingDown) return;
  _shuttingDown = YES;
  ATSend(_connection,@"quit",nil,nil);
  __weak ATSession *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,14*NSEC_PER_SEC),dispatch_get_main_queue(),^{
    [weakSelf end:NO];
  });
}
- (NSInteger)liveBrowserCount {
  NSInteger count = 0;
  for (id target in _views.objectEnumerator)
    if ([target isKindOfClass:NCChromiumView.class] && [(NCChromiumView *)target browserReady]) ++count;
  return count;
}
#if ATLAS_ISOLATION_TEST
- (pid_t)testHostPID { return _ready ? xpc_connection_get_pid(_connection) : 0; }
#endif
@end

// The Swift entry point continues to use NCApplication. It no longer executes
// CefDoMessageLoopWork or interposes on AppKit event dispatch.
@implementation NCApplication
@end
@implementation NCChromiumRuntime
+ (void)configureMeshPort:(uint16_t)port { meshPort = port; }
+ (BOOL)start { return [ATSession connect] != nil; }
+ (BOOL)isStarted { return ATSession.current.ready; }
+ (NSInteger)liveBrowserCount { return [ATSession.current liveBrowserCount]; }
+ (NSString *)engineVersion { return ATSession.current.version ?: @"Chromium"; }
+ (void)shutdownWithCompletion:(void (^)(BOOL))completion {
  ATSession *session = ATSession.current;
  if (session) [session shutdown:completion];
  else dispatch_async(dispatch_get_main_queue(),^{ completion(YES); });
}
+ (void)shutdown { [ATSession.current shutdown:^(BOOL clean){}]; }
+ (BOOL)openExtensionsWithProfileIdentifier:(NSString *)profileIdentifier { return NO; }
@end
