// XPC service entry point. All CEF runtime and browser ownership stays here.
#import "HostView.h"
#import <libproc.h>
#include <algorithm>

static NSURL *ATParentBundle() {
  return NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent;
}
static BOOL ATIsBundledClient(xpc_connection_t peer) {
  if (xpc_connection_get_euid(peer) != geteuid()) return NO;
  char executable[PROC_PIDPATHINFO_MAXSIZE] = {};
  if (proc_pidpath(xpc_connection_get_pid(peer),executable,sizeof(executable)) <= 0) return NO;
  NSURL *path = [NSURL fileURLWithFileSystemRepresentation:executable isDirectory:NO relativeToURL:nil];
  NSBundle *client = [NSBundle bundleWithURL:ATParentBundle()];
  return [client.executableURL.URLByResolvingSymlinksInPath.path isEqual:path.URLByResolvingSymlinksInPath.path] &&
      [[client.bundleIdentifier stringByAppendingString:@".host"] isEqual:NSBundle.mainBundle.bundleIdentifier];
}

@interface ATBrowserHost : NSObject <NCChromiumViewDelegate>
- (instancetype)initWithPeer:(xpc_connection_t)peer;
- (void)receive:(xpc_object_t)message;
- (void)finish:(BOOL)reply;
@end
static ATBrowserHost *host;
@implementation ATBrowserHost {
  xpc_connection_t _peer;
  NSMutableDictionary<NSString *,NCChromiumView *> *_tabs;
  NSMutableDictionary<NSString *,NSWindow *> *_extensions;
  NSMutableDictionary<NSString *,NSDictionary *> *_states;
  id<NSObject> _lifetime;
  BOOL _ready, _stopping;
}
- (instancetype)initWithPeer:(xpc_connection_t)peer {
  if ((self = [super init])) {
    _peer = peer;
    _tabs = [NSMutableDictionary dictionary];
    _extensions = [NSMutableDictionary dictionary];
    _states = [NSMutableDictionary dictionary];
    _lifetime = [NSProcessInfo.processInfo beginActivityWithOptions:
        NSActivitySuddenTerminationDisabled | NSActivityAutomaticTerminationDisabled reason:@"Meridian browser session"];
  }
  return self;
}
- (void)finish:(BOOL)reply {
  if (_stopping) return;
  _stopping = YES;
  for (NSWindow *window in _extensions.allValues) {
    [(NCExtensionsView *)window.contentView close];
    window.contentView = nil;
  }
  [_extensions removeAllObjects];
  for (NCChromiumView *view in _tabs.allValues) {
    view.delegate = nil;
    [view.atViewport cancel];
  }
  // The runtime flushes every persistent context before and after closing its
  // browsers. Keep owners alive for those acknowledgements, including popups.
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL clean) {
    [self->_tabs removeAllObjects];
    if (reply) ATSend(self->_peer,@"shutdown",nil,@{@"clean":@(clean)});
    xpc_connection_send_barrier(self->_peer,^{
      [NSProcessInfo.processInfo endActivity:self->_lifetime];
      _exit(clean ? 0 : 1);
    });
  }];
}
- (void)reply:(NSString *)request tab:(NSString *)tab value:(id)value error:(NSError *)error {
  if (_stopping || !ATIdentifier(request)) return;
  NSMutableDictionary *outgoing = [@{@"request":request} mutableCopy];
  if (error) outgoing[@"error"] = error.localizedDescription;
  else if (value) outgoing[@"value"] = value;
  if (!ATSend(_peer,@"result",tab,outgoing))
    ATSend(_peer,@"result",tab,@{@"request":request,@"error":@"The page result is too large."});
}
- (void)drop:(NSString *)tab {
  NCChromiumView *view = _tabs[tab];
  view.delegate = nil;
  [view.atViewport cancel];
  [view close];
  [_tabs removeObjectForKey:tab];
  [_states removeObjectForKey:tab];
}
- (void)extensions:(NSString *)tab body:(NSDictionary *)body {
  NSWindow *window = _extensions[tab];
  NCExtensionsView *view = (NCExtensionsView *)window.contentView;
  NSString *action = ATString(body[@"action"]), *identifier = ATString(body[@"id"]);
  if ([action isEqual:@"create"] && !window && !_tabs[tab]) {
    NSString *profile = ATString(body[@"profile"]);
    if (!body[@"profile"] || (profile.length && !ATIdentifier(profile))) return;
    NSRect frame = NSMakeRect(0,0,640,480);
    view = [[NCExtensionsView alloc] initWithFrame:frame profileIdentifier:profile];
    __weak ATBrowserHost *weakSelf = self;
    view.onUpdate = ^(NSDictionary *snapshot, NSString *reason) {
      ATBrowserHost *owner = weakSelf;
      if (owner && !owner->_stopping)
        ATSend(owner->_peer,@"extensions",tab,snapshot ? @{@"snapshot":snapshot} :
               @{@"error":reason ?: @"Couldn’t load extensions."});
    };
    window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                          backing:NSBackingStoreBuffered defer:YES];
    window.releasedWhenClosed = NO;
    window.contentView = view;
    _extensions[tab] = window;
  } else if ([action isEqual:@"refresh"]) [view refreshExtensions];
  else if ([action isEqual:@"developer"]) [view setDeveloperMode:[body[@"enabled"] boolValue]];
  else if ([action isEqual:@"enable"]) [view setExtensionEnabled:[body[@"enabled"] boolValue] identifier:identifier];
  else if ([action isEqual:@"load"]) [view loadUnpacked];
  else if ([action isEqual:@"remove"]) [view removeExtension:identifier];
  else if ([action isEqual:@"reload"]) [view reloadExtension:identifier];
  else if ([action isEqual:@"close"]) {
    [view close]; window.contentView = nil; [_extensions removeObjectForKey:tab];
  }
}

- (void)receive:(xpc_object_t)message {
  if (_stopping) return;
  NSDictionary *body = ATPayload(message);
  if (!body) return;
  NSString *op = ATKey(message,"operation"), *tab = ATKey(message,"tab");
  if ([op isEqual:@"quit"]) { [self finish:YES]; return; }
  if (!_ready) {
    if (![op isEqual:@"start"]) return;
    [NCApplication sharedApplication];
    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"Atlas.hardwareAcceleration":@([body[@"gpu"] boolValue])}];
    NSNumber *port = body[@"meshPort"];
    if (![port isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)port) != CFNumberGetTypeID() ||
        CFNumberIsFloatType((__bridge CFNumberRef)port) || port.longLongValue < 0 || port.longLongValue > UINT16_MAX ||
        (port.intValue > 1 && port.intValue < 1024)) { [self finish:NO]; return; }
    [NCChromiumRuntime configureMeshPort:port.unsignedShortValue];
    _ready = [NCChromiumRuntime start];
    ATSend(_peer,@"ready",nil,@{@"ok":@(_ready),@"version":[NCChromiumRuntime engineVersion] ?: @""});
    if (!_ready) [self finish:NO];
    return;
  }
  if ([op isEqual:@"ping"]) { ATSend(_peer,@"pong",nil,nil); return; }
  if (!ATIdentifier(tab)) return;
  if ([op isEqual:@"extensions"]) { [self extensions:tab body:body]; return; }
  NCChromiumView *view = _tabs[tab];
  NSString *request = ATString(body[@"request"]);
  if ([op isEqual:@"create"]) {
    if (view || _extensions[tab]) return;
    NSString *profile = ATString(body[@"profile"]);
    if (![body[@"profile"] isKindOfClass:NSString.class] || (profile.length && !ATIdentifier(profile)) ||
        ![body[@"geometry"] isKindOfClass:NSDictionary.class]) {
      ATSend(_peer,@"error",tab,@{@"message":@"Invalid tab configuration."}); return;
    }
    view = [[NCChromiumView alloc] initWithFrame:NSMakeRect(0,0,640,480)
                                 privateBrowsing:[body[@"private"] boolValue] profileIdentifier:profile];
    _tabs[tab] = view;
    view.delegate = self;
    view.atViewport = [[ATViewport alloc] initWithPeer:_peer identifier:tab];
    [view atUpdateGeometry:body[@"geometry"]];
    view.zoomLevel = [body[@"zoom"] doubleValue];
    view.audioMuted = [body[@"mute"] boolValue];
    if (ATString(body[@"url"]).length) [view loadURL:body[@"url"]];
    [view atStartBrowser];
    return;
  }
  if (!view) {
    if (request.length) ATSend(_peer,@"result",tab,@{@"request":request,@"error":@"This tab has closed."});
    return;
  }
  // A delayed assistant or inspection command belongs to the document that
  // the user saw. Never apply it to a document committed during the trip.
  if (([op isEqual:@"text"] || [op isEqual:@"cookies"] || [op isEqual:@"evaluate"] || [op isEqual:@"clipImage"] ||
       [op isEqual:@"visualImage"] || [op isEqual:@"execute"] || [op isEqual:@"replace"] || [op isEqual:@"auth"] ||
       [op isEqual:@"inspect"] || [op isEqual:@"sleep"]) &&
      (![view.atViewport.documentID isEqual:body[@"document"]] || ![view.pageURL isEqual:body[@"url"]])) {
    if (ATIdentifier(request)) ATSend(_peer,@"result",tab,@{@"request":request,@"error":@"The page changed. Try again."});
    return;
  }
  NSString *text = ATString(body[@"text"]);
  if ([op isEqual:@"close"]) [self drop:tab];
  else if ([op isEqual:@"ack"]) {
    [view.atViewport acknowledge:xpc_dictionary_get_uint64(message,"sequence")];
    [view atRequestRepaint];
  }
  else if ([op isEqual:@"geometry"]) [view atUpdateGeometry:body];
  else if ([op isEqual:@"input"]) [view atInput:body];
  else if ([op isEqual:@"respond"]) [view atRespond:body];
  else if ([op isEqual:@"load"]) [view loadURL:text];
  else if ([op isEqual:@"back"]) [view goBack];
  else if ([op isEqual:@"forward"]) [view goForward];
  else if ([op isEqual:@"stop"]) [view stop];
  else if ([op isEqual:@"reload"]) [view reload];
  else if ([op isEqual:@"focus"]) [view focusPage];
  else if ([op isEqual:@"mute"]) view.audioMuted = [body[@"value"] boolValue];
  else if ([op isEqual:@"zoom"]) view.zoomLevel = [body[@"value"] doubleValue];
  else if ([op isEqual:@"find"]) [view find:text forward:[body[@"forward"] boolValue]];
  else if ([op isEqual:@"stopFind"]) [view stopFinding];
  else if ([op isEqual:@"devtools"]) [view showDeveloperTools];
  else if ([op isEqual:@"print"]) [view printPage];
  else if ([op isEqual:@"auth"]) {
    if (![view openWebsiteAuthenticationWindow]) [view.atViewport send:@"error" body:@{@"message":@"Couldn’t open the secure sign-in window."}];
  }
  else if ([op isEqual:@"cancelDownload"]) [view cancelDownload:[body[@"id"] integerValue]];
  else if ([op isEqual:@"pauseDownload"]) [view pauseDownload:[body[@"id"] integerValue]];
  else if ([op isEqual:@"resumeDownload"]) [view resumeDownload:[body[@"id"] integerValue]];
  else if ([op isEqual:@"execute"]) [view executeJavaScript:text];
  else if ([op isEqual:@"replace"]) [view replaceSelection:text];
  else if ([op isEqual:@"cancelSleep"]) [view cancelResourceSleep];
  else if (ATIdentifier(request)) {
    if ([op isEqual:@"text"]) [view getPageText:^(NSString *result){
      [self reply:request tab:tab value:result error:nil];
    }];
    else if ([op isEqual:@"clipImage"]) [view captureClipImage:^(NSData *value, NSError *error) {
      [self reply:request tab:tab value:value error:error];
    }];
    else if ([op isEqual:@"visualImage"]) [view captureVisualImage:^(NSData *value, NSError *error) {
      BOOL current = self->_tabs[tab] == view && [view.atViewport.documentID isEqual:body[@"document"]] &&
                     [view.pageURL isEqual:body[@"url"]] && !view.atViewport.hidden && !view.isLoading;
      [self reply:request tab:tab value:current ? value : nil error:error];
    }];
    else if ([op isEqual:@"cookies"]) [view getSiteCookieCount:^(NSInteger count,NSError *error){
      [self reply:request tab:tab value:@(count) error:error];
    }];
    else if ([op isEqual:@"evaluate"]) [view evaluateJavaScript:text completion:^(id result,NSError *error){
      NSError *failure = error;
      NSData *data = error ? nil : [NSJSONSerialization dataWithJSONObject:result ?: NSNull.null
                              options:NSJSONWritingFragmentsAllowed error:&failure];
      [self reply:request tab:tab value:data error:failure];
    }];
    else if ([op isEqual:@"inspect"]) [view inspectResourceSafety:^(NSDictionary *snapshot,NSError *error){
      [self reply:request tab:tab value:snapshot error:error];
    }];
    else if ([op isEqual:@"sleep"]) {
      __weak NCChromiumView *weakView = view;
      [view requestResourceSleep:text ifStillEligible:^BOOL{
        NCChromiumView *candidate = weakView;
        return candidate && candidate.atViewport.hidden && !candidate.atViewport.focused && !self->_stopping;
      } completion:^(BOOL closed){
        [self reply:request tab:tab value:@(closed) error:nil];
        if (closed) [self drop:tab];
      }];
    }
  }
}

- (void)chromiumViewDidUpdateState:(NCChromiumView *)view {
  NSString *tab = view.atViewport.identifier;
  if (_stopping || !tab || _tabs[tab] != view) return;
  NSDictionary *state = @{@"document":view.atViewport.documentID,@"url":view.pageURL,@"title":view.pageTitle,@"ready":@(view.browserReady),
      @"loading":@(view.isLoading),@"back":@(view.canGoBack),@"forward":@(view.canGoForward),
      @"progress":@(view.estimatedProgress),@"security":view.siteSecurityInfo ?: @{},
      @"cache":view.profileCachePath ?: @""};
  if (![_states[tab] isEqual:state]) {
    _states[tab] = state;
    [view.atViewport send:@"state" body:state];
  }
}
- (void)chromiumView:(NCChromiumView *)view didRequestNewTab:(NSString *)url {
  [view.atViewport send:@"newTab" body:@{@"url":url}];
}
- (void)chromiumView:(NCChromiumView *)view didCreatePopup:(NCChromiumView *)popup {
  if (_stopping) { [popup close]; return; }
  NSString *child = NSUUID.UUID.UUIDString;
  _tabs[child] = popup;
  popup.delegate = self;
  popup.atViewport = [[ATViewport alloc] initWithPeer:_peer identifier:child];
  [popup atUpdateGeometry:@{@"hidden":@YES,@"width":@(view.bounds.size.width),
      @"height":@(view.bounds.size.height),@"scale":@(view.atViewport.scale),
      @"frameRate":@(view.atViewport.frameRate)}];
  [view.atViewport send:@"popup" body:@{@"child":child,@"url":popup.pageURL}];
}
- (void)chromiumViewDidClosePopup:(NCChromiumView *)popup {
  NSString *key = popup.atViewport.identifier;
  [popup.atViewport send:@"closed" body:nil];
  [self drop:key];
}
- (void)chromiumView:(NCChromiumView *)view didFailLoad:(NSString *)message {
  [view.atViewport send:@"error" body:@{@"message":message}];
}
- (void)chromiumView:(NCChromiumView *)view didUpdateDownload:(NSDictionary *)download {
  [view.atViewport send:@"download" body:download];
}
- (void)chromiumView:(NCChromiumView *)view didFindMatches:(NSInteger)count activeMatch:(NSInteger)active {
  [view.atViewport send:@"find" body:@{@"count":@(count),@"active":@(active)}];
}
- (void)chromiumView:(NCChromiumView *)view didRequestAssistance:(NSString *)text editable:(BOOL)editable {
  [view.atViewport send:@"assistant" body:@{@"text":text,@"editable":@(editable),@"kind":view.assistanceRequestKind}];
}
@end

int main() {
  @autoreleasepool {
    xpc_main(+[](xpc_connection_t peer) {
      @autoreleasepool {
        BOOL verified = ATRequirePeer(peer,ATParentBundle());
        __block BOOL accepted = NO;
        xpc_connection_set_target_queue(peer,dispatch_get_main_queue());
        xpc_connection_set_event_handler(peer,^(xpc_object_t message) {
          @autoreleasepool {
            if (xpc_get_type(message) == XPC_TYPE_ERROR) {
              if (accepted) [host finish:NO];
              return;
            }
            if (!accepted) {
              if (host || !verified || !ATIsBundledClient(peer) || !ATPayload(message) ||
                  ![ATKey(message,"operation") isEqual:@"start"]) {
                xpc_connection_cancel(peer);
                return;
              }
              accepted = YES;
              host = [[ATBrowserHost alloc] initWithPeer:peer];
            }
            [host receive:message];
          }
        });
        xpc_connection_resume(peer);
      }
    });
  }
}
