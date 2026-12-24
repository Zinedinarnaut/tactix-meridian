#import "Session.h"
#import "Presentation.h"
#import "Prompts.h"
#include <algorithm>

// This target implements the existing Swift-facing bridge without importing
// any CEF headers, linking libcef or putting Chromium's event loop in AppKit.
static NSString *CanonicalProfile(NSString *value) {
  // An invalid ID must stay invalid, never silently become the Personal profile.
  return ATIdentifier(value) ? value.lowercaseString : [value copy];
}

@interface NCChromiumView () <ATTabSink, NSTextInputClient>
@end
@implementation NCChromiumView {
  __weak ATSession *_session;
  NSString *_tab, *_document;
  NSDictionary *_geometry;
  ATFramePresenter *_presenter;
  ATPrompts *_prompts;
  BOOL _closed, _interrupted, _focused;
  double _zoomLevel;
  BOOL _audioMuted;
  NSMutableArray *_observers;
  NSTrackingArea *_tracking;
  NSCursor *_cursor;
  NSString *_marked;
  NSRange _selection;
  NSRect _caret;
  NSEvent *_interpreting;
  double _wheelX, _wheelY;
  NSMutableSet<NSNumber *> *_downloads;
}
- (instancetype)initWithFrame:(NSRect)frame { return [self initWithFrame:frame privateBrowsing:NO]; }
- (instancetype)initWithFrame:(NSRect)frame privateBrowsing:(BOOL)privateBrowsing {
  return [self initWithFrame:frame privateBrowsing:privateBrowsing profileIdentifier:@""];
}
- (instancetype)initWithFrame:(NSRect)frame privateBrowsing:(BOOL)privateBrowsing profileIdentifier:(NSString *)profile {
  if ((self = [super initWithFrame:frame])) {
    _privateBrowsing = privateBrowsing;
    _profileIdentifier = CanonicalProfile(profile);
    _profileCachePath = @"";
    _pageURL = @""; _pageTitle = @"New tab"; _assistanceRequestKind = @"ask";
    _siteSecurityInfo = @{};
    _downloads = [NSMutableSet set];
    _cursor = NSCursor.arrowCursor;
    self.wantsLayer = YES;
    self.layer.backgroundColor = NSColor.textBackgroundColor.CGColor;
    self.layer.masksToBounds = YES;
    _presenter = [[ATFramePresenter alloc] initWithParent:self.layer];
  }
  return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { _focused = YES; [self syncGeometry]; return YES; }
- (BOOL)resignFirstResponder {
  if (_marked.length) [self unmarkText];
  _focused = NO; [self syncGeometry]; return YES;
}
- (BOOL)atHidden {
  return !self.window || !self.window.isVisible || self.window.isMiniaturized ||
      self.isHiddenOrHasHiddenAncestor || NSIsEmptyRect(self.visibleRect);
}
- (NSDictionary *)currentGeometry {
  NSWindow *window = self.window;
  NSScreen *screen = window.screen ?: NSScreen.mainScreen;
  NSInteger rate = screen.maximumFramesPerSecond;
  if (rate <= 0) rate = 60;
  if (NSProcessInfo.processInfo.lowPowerModeEnabled) rate = MIN(rate, 60);
  NSRect rect = [window convertRectToScreen:[self convertRect:self.bounds toView:nil]];
  CGFloat scale = window.backingScaleFactor ?: 1;
  CGFloat w = MAX(1,round(NSWidth(self.bounds))), h = MAX(1,round(NSHeight(self.bounds)));
  // Keep the same CSS viewport on unusually large displays. Only lower the
  // raster scale when a full Retina frame would exceed the transfer budget.
  if (!ATDimensions(ceil(w*scale),ceil(h*scale))) scale = 1;
  return @{@"width":@(w),@"height":@(h),@"scale":@(scale),
      @"frameRate":@(rate),
      @"screenWidth":@(screen.frame.size.width),@"screenHeight":@(screen.frame.size.height),
      @"x":@(round(NSMinX(rect))),@"y":@(round(NSMaxY(NSScreen.screens.firstObject.frame)-NSMaxY(rect))),
      @"hidden":@(self.atHidden),@"focus":@(_focused && window.isKeyWindow)};
}
- (BOOL)send:(NSString *)op body:(NSDictionary *)body {
  return !_closed && _tab && [_session send:op tab:_tab body:body];
}
- (void)issue:(NSString *)op body:(NSDictionary *)body completion:(ATResult)completion {
  ATSession *session = _session;
  if (_closed || !session || !_tab || !_browserReady) {
    completion(nil,ATError(@"The tab is unavailable.")); return;
  }
  [session request:op tab:_tab body:[self scoped:body] completion:completion];
}
- (NSDictionary *)scoped:(NSDictionary *)body {
  NSMutableDictionary *result = [body mutableCopy] ?: [NSMutableDictionary dictionary];
  result[@"document"] = _document ?: @"";
  result[@"url"] = _pageURL;
  return result;
}
- (void)bind:(ATSession *)session tab:(NSString *)tab {
  _session = session;
  _tab = [tab copy];
  _prompts = [[ATPrompts alloc] initWithView:self session:session tab:tab];
  [session attach:self identifier:tab];
}
- (void)connect {
  if (_closed || _tab || !self.window || _interrupted) return;
  ATSession *session = [ATSession connect];
  if (!session) { [self atDisconnected]; return; }
  [self bind:session tab:NSUUID.UUID.UUIDString];
  _geometry = [self currentGeometry];
  if (![self send:@"create" body:@{@"profile":_profileIdentifier,@"private":@(_privateBrowsing),
        @"url":_pageURL,@"mute":@(_audioMuted),@"zoom":@(_zoomLevel),@"geometry":_geometry}]) {
    [session detach:_tab]; [self atDisconnected];
  }
}
- (void)syncGeometry {
  if (_closed || !_tab) return;
  NSDictionary *geometry = [self currentGeometry];
  if ([_geometry isEqual:geometry]) return;
  _geometry = geometry;
  if ([geometry[@"hidden"] boolValue]) {
    [_presenter reset]; [_prompts cancel];
  }
  [self send:@"geometry" body:geometry];
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  for (id observer in _observers) [center removeObserver:observer];
  _observers = [NSMutableArray array];
  if (self.window) {
    __weak NCChromiumView *weakSelf = self;
    for (NSString *name in @[NSProcessInfoPowerStateDidChangeNotification,
                            NSApplicationDidChangeScreenParametersNotification]) {
      [_observers addObject:[center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
          usingBlock:^(NSNotification *note){ [weakSelf syncGeometry]; }]];
    }
    for (NSString *name in @[NSWindowDidBecomeKeyNotification,NSWindowDidResignKeyNotification,
          NSWindowDidMiniaturizeNotification,NSWindowDidDeminiaturizeNotification,NSWindowDidMoveNotification,
          NSWindowDidChangeOcclusionStateNotification,NSWindowDidChangeScreenNotification]) {
      [_observers addObject:[center addObserverForName:name object:self.window queue:nil usingBlock:^(NSNotification *note){
        [weakSelf syncGeometry];
      }]];
    }
    [self connect];
  }
  [self syncGeometry];
}
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self syncGeometry]; }
- (void)viewDidHide { [super viewDidHide]; [self syncGeometry]; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self syncGeometry]; }
- (void)layout {
  [super layout];
  [_presenter layout:self.bounds];
  [self syncGeometry];
}
- (void)atFrame:(xpc_object_t)message done:(void (^)(void))completion {
  if (_closed || self.atHidden) { completion(); return; }
  [_presenter consume:message completion:completion];
}
- (void)atDisconnected {
  if (_closed || _interrupted) return;
  _interrupted = YES; _tab = nil; _session = nil; _geometry = nil;
  _isLoading = _browserReady = _resourceSleepClosing = _canGoBack = _canGoForward = NO;
  _estimatedProgress = 0; _siteSecurityInfo = @{}; _profileCachePath = @"";
  _cursor = NSCursor.arrowCursor; _marked = nil;
  [_downloads removeAllObjects];
  [_presenter reset]; [_prompts cancel]; _prompts = nil;
  if ([_delegate respondsToSelector:@selector(chromiumViewHostDidDisconnect:)])
    [_delegate chromiumViewHostDidDisconnect:self];
  else if ([_delegate respondsToSelector:@selector(chromiumView:didFailLoad:)])
    [_delegate chromiumView:self didFailLoad:@"The browser process stopped. Reload to try again."];
}
- (void)atReceive:(NSString *)op body:(NSDictionary *)body {
  if (_closed) return;
  id<NCChromiumViewDelegate> delegate = self.delegate;
  if ([op isEqual:@"state"]) {
    _document = ATString(body[@"document"]);
    _pageURL = ATString(body[@"url"]); _pageTitle = ATString(body[@"title"]);
    _browserReady = [body[@"ready"] boolValue]; _isLoading = [body[@"loading"] boolValue];
    _canGoBack = [body[@"back"] boolValue]; _canGoForward = [body[@"forward"] boolValue];
    _estimatedProgress = [body[@"progress"] doubleValue];
    _profileCachePath = ATString(body[@"cache"]); _siteSecurityInfo = body[@"security"] ?: @{};
    if ([delegate respondsToSelector:@selector(chromiumViewDidUpdateState:)]) [delegate chromiumViewDidUpdateState:self];
  } else if ([op isEqual:@"hidePopup"]) [_presenter hidePopup];
  else if ([op isEqual:@"cursor"]) [self atCursor:ATString(body[@"name"])];
  else if ([op isEqual:@"caret"]) {
    _caret = NSMakeRect([body[@"x"] doubleValue],[body[@"y"] doubleValue],1,[body[@"h"] doubleValue]);
    [self.inputContext invalidateCharacterCoordinates];
  } else if ([op isEqual:@"error"]) {
    if ([delegate respondsToSelector:@selector(chromiumView:didFailLoad:)])
      [delegate chromiumView:self didFailLoad:ATString(body[@"message"])];
  } else if ([op isEqual:@"newTab"]) {
    if ([delegate respondsToSelector:@selector(chromiumView:didRequestNewTab:)])
      [delegate chromiumView:self didRequestNewTab:ATString(body[@"url"])];
  } else if ([op isEqual:@"popup"]) {
    NSString *child = ATString(body[@"child"]);
    if (!ATIdentifier(child)) return;
    if (![delegate respondsToSelector:@selector(chromiumView:didCreatePopup:)]) {
      [_session send:@"close" tab:child body:nil]; return;
    }
    NCChromiumView *popup = [[NCChromiumView alloc] initWithFrame:self.bounds privateBrowsing:_privateBrowsing
                                                 profileIdentifier:_profileIdentifier];
    popup->_pageURL = ATString(body[@"url"]);
    [popup bind:_session tab:child];
    [delegate chromiumView:self didCreatePopup:popup];
  } else if ([op isEqual:@"closed"]) {
    [self close];
    if ([delegate respondsToSelector:@selector(chromiumViewDidClosePopup:)]) [delegate chromiumViewDidClosePopup:self];
  } else if ([op isEqual:@"download"]) {
    NSNumber *key = body[@"id"];
    if (key) {
      if ([body[@"inProgress"] boolValue]) [_downloads addObject:key]; else [_downloads removeObject:key];
    }
    if ([delegate respondsToSelector:@selector(chromiumView:didUpdateDownload:)])
      [delegate chromiumView:self didUpdateDownload:body];
  } else if ([op isEqual:@"find"]) {
    if ([delegate respondsToSelector:@selector(chromiumView:didFindMatches:activeMatch:)])
      [delegate chromiumView:self didFindMatches:[body[@"count"] integerValue] activeMatch:[body[@"active"] integerValue]];
  } else if ([op isEqual:@"assistant"]) {
    _assistanceRequestKind = ATString(body[@"kind"]);
    if ([delegate respondsToSelector:@selector(chromiumView:didRequestAssistance:editable:)])
      [delegate chromiumView:self didRequestAssistance:ATString(body[@"text"]) editable:[body[@"editable"] boolValue]];
  } else [_prompts receive:op body:body];
}

- (void)loadURL:(NSString *)url {
  if (_closed || !url.length) return;
  _pageURL = [url copy]; _document = nil; _siteSecurityInfo = @{};
  if (_tab) {
    if (![self send:@"load" body:@{@"text":url}]) [self atReceive:@"error" body:@{@"message":@"This address is too long."}];
  } else {
    _interrupted = NO;
    [self connect];
  }
}
- (void)goBack { [self send:@"back" body:nil]; }
- (void)goForward { [self send:@"forward" body:nil]; }
- (void)stop { [self send:@"stop" body:nil]; }
- (void)reload {
  if (!_interrupted) { [self send:@"reload" body:nil]; return; }
  NSURL *url = [NSURL URLWithString:_pageURL];
  if (![@[@"https",@"http"] containsObject:url.scheme.lowercaseString] || !url.host.length || url.user || url.password) {
    [self atReceive:@"error" body:@{@"message":@"Enter a web address to open this tab again."}]; return;
  }
  // Only a user-initiated navigation to a normal URL may reattach a lost
  // tab. Never replay a POST, privileged URL, script or form input.
  [self loadURL:_pageURL];
}
- (double)zoomLevel { return _zoomLevel; }
- (void)setZoomLevel:(double)value { _zoomLevel = value; [self send:@"zoom" body:@{@"value":@(value)}]; }
- (BOOL)audioMuted { return _audioMuted; }
- (void)setAudioMuted:(BOOL)value { _audioMuted = value; [self send:@"mute" body:@{@"value":@(value)}]; }
- (BOOL)cancelDownload:(NSInteger)i { return [_downloads containsObject:@(i)] && [self send:@"cancelDownload" body:@{@"id":@(i)}]; }
- (BOOL)pauseDownload:(NSInteger)i { return [_downloads containsObject:@(i)] && [self send:@"pauseDownload" body:@{@"id":@(i)}]; }
- (BOOL)resumeDownload:(NSInteger)i { return [_downloads containsObject:@(i)] && [self send:@"resumeDownload" body:@{@"id":@(i)}]; }
- (void)find:(NSString *)text forward:(BOOL)forward { [self send:@"find" body:@{@"text":text,@"forward":@(forward)}]; }
- (void)stopFinding { [self send:@"stopFind" body:nil]; }
- (void)focusPage { [self.window makeFirstResponder:self]; [self send:@"focus" body:nil]; }
- (void)getPageText:(void (^)(NSString *))completion {
  [self issue:@"text" body:nil completion:^(id value,NSError *error){completion(ATString(value));}];
}
- (void)captureClipImage:(void (^)(NSData *, NSError *))completion {
  [self issue:@"clipImage" body:nil completion:^(id value, NSError *error) {
    if ([value isKindOfClass:NSData.class] && [value length] && [value length] <= 5*1024*1024)
      completion(value, nil);
    else completion(nil, error ?: ATError(@"The page preview is unavailable."));
  }];
}
- (void)captureVisualImage:(void (^)(NSData *, NSError *))completion {
  NSString *document = _document, *url = _pageURL;
  if (_privateBrowsing || !document.length || _isLoading || self.atHidden) {
    completion(nil, ATError(@"This page is unavailable.")); return;
  }
  [self issue:@"visualImage" body:nil completion:^(id value, NSError *error) {
    if (!error && !self->_closed && !self->_interrupted && !self->_isLoading && !self.atHidden &&
        [self->_document isEqual:document] && [self->_pageURL isEqual:url] &&
        [value isKindOfClass:NSData.class] && [value length] && [value length] <= 5*1024*1024)
      completion(value, nil);
    else completion(nil, error ?: ATError(@"This page is unavailable."));
  }];
}
- (void)getSiteCookieCount:(void (^)(NSInteger,NSError *))completion {
  [self issue:@"cookies" body:nil completion:^(id value,NSError *error){completion([value integerValue],error);}];
}
- (void)executeJavaScript:(NSString *)script { [self send:@"execute" body:[self scoped:@{@"text":script}]]; }
- (void)replaceSelection:(NSString *)text { [self send:@"replace" body:[self scoped:@{@"text":text}]]; }
- (void)evaluateJavaScript:(NSString *)expression completion:(void (^)(id,NSError *))completion {
  [self issue:@"evaluate" body:@{@"text":expression} completion:^(id data,NSError *error){
    if (error || ![data isKindOfClass:NSData.class]) { completion(nil,error ?: ATError(@"Invalid page response.")); return; }
    NSError *failure = nil;
    id result = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:&failure];
    completion(result,failure);
  }];
}
- (void)inspectResourceSafety:(void (^)(NSDictionary<NSString *, id> *,NSError *))completion {
  [self issue:@"inspect" body:nil completion:^(id value,NSError *error){ completion(value,error); }];
}
- (void)requestResourceSleep:(NSString *)token completion:(void (^)(BOOL))completion {
  [self requestResourceSleep:token ifStillEligible:^{return YES;} completion:completion];
}
- (void)requestResourceSleep:(NSString *)token ifStillEligible:(BOOL (^)(void))eligibility completion:(void (^)(BOOL))completion {
  if (_resourceSleepClosing || !self.atHidden || !eligibility()) { completion(NO); return; }
  _resourceSleepClosing = YES;
  __weak NCChromiumView *weakSelf = self;
  [self issue:@"sleep" body:@{@"text":token} completion:^(id value,NSError *error){
    NCChromiumView *view = weakSelf;
    BOOL closed = !error && [value boolValue];
    if (view) view->_resourceSleepClosing = NO;
    if (closed) [view close];
    completion(closed);
  }];
}
- (void)cancelResourceSleep { [self send:@"cancelSleep" body:nil]; }
- (BOOL)openExtensionsManager { return NO; }
- (BOOL)openWebsiteAuthenticationWindow {
  return !_privateBrowsing && _browserReady && !_isLoading && !self.atHidden &&
      [_siteSecurityInfo[@"status"] isEqual:@"secure"] && [_siteSecurityInfo[@"url"] isEqual:_pageURL] &&
      [self send:@"auth" body:[self scoped:nil]];
}
- (void)showDeveloperTools { [self send:@"devtools" body:nil]; }
- (void)printPage { [self send:@"print" body:nil]; }
- (void)close {
  if (_closed) return;
  [_prompts cancel];
  [self send:@"close" body:nil];
  _closed = YES; _browserReady = NO;
  if (_tab) [_session detach:_tab];
  _session = nil; _tab = nil;
  [_presenter reset];
  for (id observer in _observers) [NSNotificationCenter.defaultCenter removeObserver:observer];
  [_observers removeAllObjects];
}
- (void)dealloc { [self close]; }
#include "ClientInput.inc"
@end

@interface NCExtensionsView () <ATTabSink>
@end
@implementation NCExtensionsView {
  __weak ATSession *_session;
  NSString *_identifier, *_profile;
}
- (instancetype)initWithFrame:(NSRect)frame profileIdentifier:(NSString *)profileIdentifier {
  if ((self = [super initWithFrame:frame])) _profile = CanonicalProfile(profileIdentifier);
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window) [self refreshExtensions]; else [self close];
}
- (void)perform:(NSString *)action identifier:(NSString *)identifier enabled:(BOOL)enabled {
  if (_identifier) [_session send:@"extensions" tab:_identifier
      body:@{@"action":action,@"id":identifier ?: @"",@"enabled":@(enabled),@"profile":_profile}];
}
- (void)refreshExtensions {
  if (!self.window) return;
  if (_identifier) { [self perform:@"refresh" identifier:nil enabled:NO]; return; }
  _session = [ATSession connect];
  if (!_session) { [self atDisconnected]; return; }
  _identifier = NSUUID.UUID.UUIDString;
  [_session attach:self identifier:_identifier];
  [self perform:@"create" identifier:nil enabled:NO];
}
- (void)atReceive:(NSString *)op body:(NSDictionary *)body {
  if ([op isEqual:@"extensions"] && _onUpdate) _onUpdate(body[@"snapshot"],body[@"error"]);
}
- (void)atDisconnected {
  _session = nil; _identifier = nil;
  if (_onUpdate) _onUpdate(nil,@"The browser process stopped. Try again to reconnect.");
}
- (void)setDeveloperMode:(BOOL)enabled { [self perform:@"developer" identifier:nil enabled:enabled]; }
- (void)loadUnpacked { [self perform:@"load" identifier:nil enabled:NO]; }
- (void)setExtensionEnabled:(BOOL)enabled identifier:(NSString *)identifier { [self perform:@"enable" identifier:identifier enabled:enabled]; }
- (void)removeExtension:(NSString *)identifier { [self perform:@"remove" identifier:identifier enabled:NO]; }
- (void)reloadExtension:(NSString *)identifier { [self perform:@"reload" identifier:identifier enabled:NO]; }
- (void)close {
  [self perform:@"close" identifier:nil enabled:NO];
  if (_identifier) [_session detach:_identifier];
  _identifier = nil; _session = nil;
}
- (void)dealloc { [self close]; }
@end
