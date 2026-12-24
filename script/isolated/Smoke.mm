// End-to-end validation using generated content and a fresh, disposable root.
// This executable never loads CEF. Only the test service in its own signed
// .app can be suspended or stopped here.
#if !ATLAS_ISOLATION_TEST
#error Fixture-only executable
#endif
#import "Session.h"
#import "Prompts.h"
#import <mach-o/dyld.h>
#import <libproc.h>
#include <signal.h>
#include <unistd.h>

static BOOL gpu;
static NSString *base;
static NSWindow *window;
static NSUInteger frames, ticks, failures;
static uint32_t lastPixel;
static BOOL renderedWithMetal;
static NSUInteger width, height;
static pid_t stopped;
static NSString *phase = @"startup";
static NSUInteger popupCount=0;
static BOOL matchesField(NCChromiumView *view, NSString *text);
static void resumeStopped() { if (stopped > 0) kill(stopped,SIGCONT); }

static void check(BOOL condition,const char *message) {
  fprintf(stderr,"%s %s\n",condition?"PASS":"FAIL",message);
  if (!condition) ++failures;
}
static void spin(double duration) {
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:duration];
  do {
    @autoreleasepool {
      NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
          untilDate:[NSDate dateWithTimeIntervalSinceNow:0.005] inMode:NSDefaultRunLoopMode dequeue:YES];
      // Never route a person's real input to a synthetic page. The fixture
      // supplies all interaction directly to its own NSView.
      if (event && event.type!=NSEventTypeKeyDown && event.type!=NSEventTypeKeyUp &&
          event.type!=NSEventTypeFlagsChanged) [NSApp sendEvent:event];
      [NSApp updateWindows];
    }
  } while (end.timeIntervalSinceNow>0);
}
static BOOL until(BOOL (^condition)(void),double timeout=6) {
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
  for (;;) {
    if (condition()) return YES;
    if (end.timeIntervalSinceNow<=0) return NO;
    spin(0.01);
  }
}
static BOOL isTestHost(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE] = {};
  if (pid <= 1 || pid == getpid() || proc_pidpath(pid,path,sizeof(path))<=0) return NO;
  NSString *xpc = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/XPCServices/AtlasHost.xpc"];
  NSBundle *service = [NSBundle bundleWithPath:xpc];
  return ATIdentifier([service objectForInfoDictionaryKey:@"AtlasTestRun"]) &&
    [service.executablePath.stringByResolvingSymlinksInPath isEqual:
      [NSString stringWithUTF8String:path].stringByResolvingSymlinksInPath];
}
static BOOL uiIsNative() {
  for (uint32_t i=0;i<_dyld_image_count();++i)
    if (strstr(_dyld_get_image_name(i),"Chromium Embedded Framework")) return NO;
  return YES;
}
static int children(pid_t pid) {
  pid_t entries[512];
  int count=proc_listchildpids(pid,entries,sizeof(entries)), found=0;
  for(int i=0; i<count && i<512; ++i) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {};
    if (proc_pidpath(entries[i],path,sizeof(path))>0 && strstr(path,"/AtlasHost.xpc/Contents/Frameworks/Meridian Helper")) ++found;
  }
  return found;
}
static BOOL ready(NCChromiumView *view,NSString *title) {
  return until(^BOOL{ return view.browserReady && !view.isLoading && [view.pageTitle isEqual:title]; });
}
static id evaluate(NCChromiumView *view,NSString *js) {
  __block id result;
  __block BOOL done = NO;
  [view evaluateJavaScript:js completion:^(id value,NSError *error) {
    if (!error) result = value;
    done = YES;
  }];
  until(^BOOL{return done;},3);
  return result;
}
static BOOL visualResult(NCChromiumView *view, BOOL approved) {
  __block BOOL done = NO, matches = NO;
  [view captureVisualImage:^(NSData *data, NSError *error) {
    matches = approved ? !error && [[NSBitmapImageRep alloc] initWithData:data].pixelsWide > 0
                       : error && data == nil;
    done = YES;
  }];
  return until(^BOOL{ return done; }, 5) && matches;
}
static BOOL matchesField(NCChromiumView *view, NSString *text) {
  // Input travels on the renderer input queue. A DevTools evaluation is *not*
  // a barrier for that queue, particularly under parallel build load.
  __block NSUInteger attempts=0;
  BOOL found = until(^BOOL{
    ++attempts;
    return [evaluate(view,@"document.querySelector('input').value") isEqual:text];
  },2);
  if (!found || attempts>1) fprintf(stderr,"fixture input phase=%s length=%ld expected=%ld attempts=%ld focus=%d entry=%d\n",
      phase.UTF8String,(long)[evaluate(view,@"document.querySelector('input').value.length") integerValue],
      (long)text.length,(long)attempts,[evaluate(view,@"document.hasFocus()") boolValue],
      [evaluate(view,@"document.activeElement.id==='entry'") boolValue]);
  return found;
}
static void click(NCChromiumView *view, CGFloat x, CGFloat y) {
  NSPoint p = [view convertPoint:NSMakePoint(x,y) toView:nil];
  auto mouse = ^NSEvent *(NSEventType type) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
      windowNumber:window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
  };
  [view mouseDown:mouse(NSEventTypeLeftMouseDown)];
  [view mouseUp:mouse(NSEventTypeLeftMouseUp)];
}
static void typeKey(NCChromiumView *view,NSString *key,int code) {
  auto event = ^NSEvent *(NSEventType type) {
    return [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
      windowNumber:window.windowNumber context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code];
  };
  [view keyDown:event(NSEventTypeKeyDown)];
  [view keyUp:event(NSEventTypeKeyUp)];
}
static void show(NCChromiumView *view) {
  window.contentView = view;
  [window makeKeyAndOrderFront:nil];
  [window makeFirstResponder:view];
  [window displayIfNeeded];
  spin(0.08);
}
@interface Observer : NSObject<NCChromiumViewDelegate>
@property(nonatomic) NSUInteger disconnections;
#if ATLAS_CIRCUIT_PROBE
@property(nonatomic) NSInteger networkError;
#endif
@property(nonatomic) NSInteger matches;
@property(nonatomic) BOOL downloaded;
@property(nonatomic,strong) NCChromiumView *popup;
@end
@implementation Observer
- (void)chromiumView:(NCChromiumView *)view didUpdateDownload:(NSDictionary<NSString *,id> *)download {
  if ([download[@"complete"] boolValue]) _downloaded = YES;
}
- (void)chromiumViewHostDidDisconnect:(NCChromiumView *)view {
  ++_disconnections;
  if (_disconnections>1) fprintf(stderr,"fixture second disconnect active=%d popup=%d phase=%s\n",
      view.window!=nil,view==_popup,phase.UTF8String);
}
- (void)chromiumView:(NCChromiumView *)view didFailLoad:(NSString *)message {
#if ATLAS_CIRCUIT_PROBE
  // The production bridge appends Chromium's numeric main-frame error.
  // Keep arbitrary page text and URLs out of the probe result.
  NSRange start = [message rangeOfString:@" (" options:NSBackwardsSearch];
  if (start.location != NSNotFound && [message hasSuffix:@")"])
    _networkError = [[message substringFromIndex:NSMaxRange(start)] integerValue];
  fprintf(stderr,"fixture Chromium net error %ld\n",(long)_networkError);
#else
  fprintf(stderr,"fixture: page reported an error (length=%zu)\n",message.length);
#endif
}
- (void)chromiumView:(NCChromiumView *)view didFindMatches:(NSInteger)count activeMatch:(NSInteger)active { _matches=count; }
- (void)chromiumView:(NCChromiumView *)view didCreatePopup:(NCChromiumView *)popup {
  if (++popupCount>1) fprintf(stderr,"fixture additional popup phase=%s\n",phase.UTF8String);
  _popup=popup; popup.delegate=self;
}
- (void)chromiumViewDidClosePopup:(NCChromiumView *)popup { if (_popup==popup) _popup=nil; }
@end

static NCChromiumView *make(Observer *observer,NSString *path,BOOL ephemeral, NSString *profile) {
  NCChromiumView *view = [[NCChromiumView alloc] initWithFrame:NSMakeRect(0,0,680,460)
      privateBrowsing:ephemeral profileIdentifier:profile];
  view.delegate = observer;
  [view loadURL:[base stringByAppendingString:path]];
  show(view);
  return view;
}
static NSDictionary *inspect(NCChromiumView *view) {
  __block NSDictionary *report=nil;
  [view inspectResourceSafety:^(NSDictionary<NSString *,id> *snapshot,NSError *error){
    report=error ? @{} : snapshot;
  }];
  until(^BOOL{ return report!=nil; },3);
  return report;
}
static void reopen() {
  Observer *observer=[Observer new];
  NCChromiumView *view=make(observer,@"/check",NO,@"");
  BOOL loaded=until(^BOOL{return view.browserReady && !view.isLoading && [view.pageTitle isEqual:@"Check"];},18);
  check(loaded,"persistent fixture loaded in the relaunched service");
  NSDictionary *saved=loaded ? evaluate(view,@"({cookie:document.cookie.includes('restart=present'),stored:localStorage.getItem('fixture')==='saved'})") : nil;
  if (![saved isKindOfClass:NSDictionary.class]) saved=nil;
  check(saved!=nil,"relaunch can read the fixture's storage status");
  check([saved[@"cookie"] boolValue],"persistent cookie survives clean app and service relaunch");
  check([saved[@"stored"] boolValue],"localStorage survives clean app and service relaunch");
  NCChromiumView *ephemeral=make(observer,@"/check",YES,@"");
  check(ready(ephemeral,@"Check") && [evaluate(ephemeral,@"document.cookie==='' && localStorage.length===0") boolValue],
        "private data did not survive relaunch");
  [ephemeral close]; [view close];
}
static void fileActions(NCChromiumView *view, Observer *observer) {
  NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:
     [@"atlas-ui-test-" stringByAppendingString:[NSBundle.mainBundle objectForInfoDictionaryKey:@"AtlasTestRun"]]];
  [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *image=[folder stringByAppendingPathComponent:@"Image.png"];
  NSString *download=[folder stringByAppendingPathComponent:@"atlas-fixture.txt"];
  phase=@"files";
  __block BOOL menu = NO, offered = NO;
  ATFixtureChoice = ^NSDictionary *(NSString *kind,NSDictionary *body){
    if ([kind isEqual:@"menu"]) {
      for (NSDictionary *item in body[@"items"]) {
        if ([item[@"title"] hasPrefix:@"Save Image As"] && [item[@"enabled"] boolValue]) {
          menu=YES; return @{@"command":item[@"id"]};
        }
      }
      return @{};
    }
    if ([kind isEqual:@"save"]) {
      if ([body[@"png"] boolValue]) { offered=YES; return @{@"path":image}; }
      if ([body[@"name"] isEqual:@"atlas-fixture.txt"]) return @{@"path":download};
      return @{};
    }
    return nil;
  };
  NSPoint p=[view convertPoint:NSMakePoint(400,140) toView:nil];
  auto right = ^NSEvent *(NSEventType type) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
      windowNumber:window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
  };
  check(until(^BOOL{return [evaluate(view,@"document.elementFromPoint(400,140)?.naturalWidth===35") boolValue];},3),
        "image decoded beneath click location after history traversal");
  [view rightMouseDown:right(NSEventTypeRightMouseDown)];
  [view rightMouseUp:right(NSEventTypeRightMouseUp)];
  check(until(^BOOL{return menu;},2),"real hit-tested image context menu");
  BOOL saved = until(^BOOL{return [NSFileManager.defaultManager fileExistsAtPath:image];},5);
  if (!saved) fprintf(stderr,"fixture missing image menu=%d picker=%d sheet=%d popup=%d\n",menu,offered,
      window.attachedSheet!=nil,observer.popup!=nil);
  check(saved && [[NSBitmapImageRep alloc] initWithData:[NSData dataWithContentsOfFile:image]].pixelsWide==35,
      "inline image saved from host bytes to selected fixture path");
  click(view,392,257);
  check(until(^BOOL{return observer.downloaded;},6) &&
        [[NSString stringWithContentsOfFile:download encoding:NSUTF8StringEncoding error:nil]
            isEqual:@"Atlas generated download\n"],"download and completion reach client");
  ATFixtureChoice=nil;
}
static void shieldsFixture(NCChromiumView *view, BOOL enabled) {
  // EasyList explicitly disables generic hiding on 127.0.0.1 and localhost.
  // Use a Chromium loopback subdomain to exercise the actual production rules.
  NSString *fixture = [base stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"shields.localhost"];
  [view executeJavaScript:@"document.cookie='shieldsTest=first;Path=/;SameSite=None;Secure'"];
  check([evaluate(view,@"document.cookie.includes('shieldsTest=first')") isEqual:@YES],"first-party cookie available");
  [view loadURL:[fixture stringByAppendingString:@"/shields"]];
  BOOL loaded=ready(view,@"Shields");
  check(loaded,"shields fixture loaded");
  if (!loaded) return;
  check([evaluate(view,@"window.ordinary?.referrer") isEqual:@YES],"ordinary script runs with same-site referrer");
  check([evaluate(view,@"window.ordinary?.gpc") isEqual:@(enabled)],"same-site Sec-GPC follows shields");
  check([evaluate(view,@"window.foreign?.gpc") isEqual:@(enabled)],"cross-site script runs and Sec-GPC follows shields");
  check([evaluate(view,@"window.foreign?.referrer") isEqual:@(!enabled)],"only cross-site referrer stripped by shields");
  if (enabled) check([evaluate(view,@"window.foreign?.cookie") isEqual:@NO],"cross-site script receives no first-party cookie");
  check([evaluate(view,@"!!window.adScript") isEqual:@(!enabled)],"EasyList script follows shields");
  check([evaluate(view,@"!!window.tracker") isEqual:@(!enabled)],"EasyPrivacy script follows shields");
  check([evaluate(view,@"!!window.redirected") isEqual:@(!enabled)],"redirect to tracking script follows shields");
  check(until(^BOOL{
    return [evaluate(view,@"getComputedStyle(document.getElementById('ad_banner')).display==='none'") isEqual:@(enabled)];
  },3),"cosmetic ad filtering follows shields");
  check([evaluate(view,@"document.getElementById('story').offsetHeight>0") isEqual:@YES],"ordinary content remains visible");
  check(until(^BOOL{
    id count=view.siteSecurityInfo[@"shieldBlocked"];
    return enabled ? [count isEqual:@3] : count==nil;
  },3),"site info reports each blocked script once only when shields are enabled");
  [view loadURL:[base stringByAppendingString:@"/check"]];
  check(ready(view,@"Check") && (!enabled || until(^BOOL{
    return [view.siteSecurityInfo[@"shieldBlocked"] isEqual:@0];
  },3)),"shield count resets on navigation");
  if (enabled) check([evaluate(view,@"document.cookie.includes('shieldsTest=first')") isEqual:@YES],
                     "cross-site script cannot overwrite a first-party cookie");
  [view executeJavaScript:@"document.cookie='shieldsTest=;Path=/;Max-Age=0;SameSite=None;Secure'"];
}
static void run(BOOL shields) {
  Observer *observer = [Observer new];
  check([NCChromiumRuntime start],"client accepts asynchronous start");
  NCChromiumView *view = make(observer,@"/first",NO,@"");
  check(ready(view,@"One"),"host loaded generated page");
  pid_t pid = ATSession.current.testHostPID;
  check(isTestHost(pid),"Chromium browser is the separate, bundled XPC executable");
  check(uiIsNative(),"no CEF framework loaded in client");
  check(children(pid)>=2 && children(getpid())==0,"Chromium helper processes belong to host");
  check(until(^BOOL{ return frames && (lastPixel & 0xffffff)==0x116622; },3),"finished tab has exact fixture pixels");
  fprintf(stderr,"client=%d host=%d helpers=%d frames=%zu size=%zux%zu metal=%d\n",
      getpid(),pid,children(pid),frames,width,height,renderedWithMetal);
  check(frames && renderedWithMetal==gpu,"expected GPU or software presentation");
  if (!view.browserReady || !isTestHost(pid)) return;
  // Let the spare transfer surface expire. The next paint must still replace
  // the displayed image, with no reload and no change to the rendering path.
  spin(2.15);
  [view executeJavaScript:@"document.body.style.backgroundColor='#224477'"];
  check(until(^BOOL{return (lastPixel & 0xffffff)==0x224477 && renderedWithMetal==gpu;},3),
        "first paint after idle buffer release");
  [view executeJavaScript:@"document.body.style.backgroundColor=''"];
  check(until(^BOOL{return (lastPixel & 0xffffff)==0x116622;},3),"original frame restored");
  check([view.siteSecurityInfo[@"status"] isEqual:@"insecure"],"HTTP security state");
  __block NSString *pageText = nil;
  [view getPageText:^(NSString *text){pageText=text;}];
  check(until(^BOOL{return [pageText containsString:@"Atlas sample"];},2),"page text returned through XPC");
  check([[evaluate(view,@"[null,42]") lastObject] isEqual:@42],"JavaScript result with JSON null");
  check(visualResult(view, YES), "Dot captures only a visible, eligible fixture viewport");
  check([evaluate(view, @"document.getElementById('entry').type='password';"
                       "document.createTreeWalker=()=>({nextNode:()=>null});true") boolValue] &&
        visualResult(view, NO), "Dot declines a password even with spoofed page DOM methods");
  check([evaluate(view, @"delete document.createTreeWalker;document.getElementById('entry').type='text';true") boolValue],
        "restore generated input after visual protection check");
  [view find:@"Atlas sample" forward:YES];
  check(until(^BOOL{return observer.matches==1;},2),"find in page");
  [view stopFinding];
  phase=@"typing";
  // A programmatic Chromium click can focus the DOM in a background window.
  // AppKit also needs an active key window to interpret the fixture's keys.
  [window makeKeyAndOrderFront:nil];
  if (!NSApp.isActive) [NSApp activateIgnoringOtherApps:YES];
  until(^BOOL{return NSApp.isActive && window.isKeyWindow;},2);
  [window makeFirstResponder:view];
  click(view,45,32);
  check(until(^BOOL{return NSApp.isActive && window.isKeyWindow && window.firstResponder==view;},5),
        "fixture window is ready for AppKit keyboard input");
  check(until(^BOOL{return [evaluate(view,@"document.hasFocus() && document.activeElement.id==='entry'") boolValue];},2),
        "click focuses both the OSR page and its input");
  typeKey(view,@"a",0); typeKey(view,@"b",11); typeKey(view,@"c",8);
  spin(0.15);
  check([evaluate(view,@"window.hitCount") isEqual:@1],"native click reaches Chromium");
  check(matchesField(view,@"abc"),"typing ABC without dropped or duplicate keys");
  phase=@"compose";
  [(id<NSTextInputClient>)view insertText:@"日" replacementRange:NSMakeRange(NSNotFound,0)];
  spin(0.1);
  check(matchesField(view,@"abc日"),"composed Unicode text");
  check(visualResult(view, NO), "Dot declines a filled form");
  NSDictionary *report=inspect(view);
  check([report[@"unsavedForm"] boolValue] && ![report.description containsString:@"abc日"],"resource check reports edits without form text");
  CGEventRef wheel = CGEventCreateScrollWheelEvent(nullptr,kCGScrollEventUnitPixel,1,-180);
  [view scrollWheel:[NSEvent eventWithCGEvent:wheel]];
  CFRelease(wheel);
  spin(0.45);
  check([evaluate(view,@"window.scrollY") doubleValue]>0,"native wheel scroll");
  [view executeJavaScript:@"scrollTo(0,0)"];
  spin(0.15);
  [window setContentSize:NSMakeSize(754,524)];
  spin(0.35);
  check([evaluate(view,@"window.innerWidth") intValue]==754 && width==754*window.backingScaleFactor &&
        height==524*window.backingScaleFactor,"resize and Retina viewport");
  view.zoomLevel=1;
  spin(0.2);
  check([evaluate(view,@"innerWidth") intValue]<754,"page zoom");
  view.zoomLevel=0;
  spin(0.25);
  phase=@"popup";
  click(view,45,205);
  check(until(^BOOL{return observer.popup!=nil;},2),"popup created in originating context");
  if (observer.popup) {
    show(observer.popup);
    check(ready(observer.popup,@"Popup") && [evaluate(observer.popup,@"!!window.opener") boolValue],"popup retains window.opener");
    [observer.popup executeJavaScript:@"window.close()"];
    check(until(^BOOL{return observer.popup==nil;},2),"script closes popup");
    [observer.popup close]; observer.popup=nil;
    show(view);
  }
  [view executeJavaScript:@"window.testDialog=false;window.testDialog=confirm('Generated Atlas test')"];
  BOOL dialog=until(^BOOL{ return window.attachedSheet!=nil; },3);
  check(dialog,"website prompt routed to native window");
  if (dialog) [window endSheet:window.attachedSheet returnCode:NSAlertFirstButtonReturn];
  spin(0.2);
  check([evaluate(view,@"window.testDialog") boolValue],"prompt result returned to originating tab");
  [view loadURL:[base stringByAppendingString:@"/second"]];
  __block BOOL rejected=NO;
  [view evaluateJavaScript:@"window.staleAction=true" completion:^(id value, NSError *error){ rejected = error!=nil; }];
  check(ready(view,@"Two") && view.canGoBack,"navigation and back availability");
  // Navigation state and the one-shot reply arrive independently over XPC.
  // Wait for both signals and check the new page separately. Never repeat
  // the original action while waiting for a response.
  check(until(^BOOL{ return rejected; },3),
        "request queued across navigation rejected before execution");
  check([evaluate(view,@"window.staleAction===undefined") boolValue],
        "the new document did not receive the queued action");
  [view goBack]; check(ready(view,@"One"),"back navigation");
  [view goForward]; check(ready(view,@"Two"),"forward navigation");
  fileActions(view,observer);
  __block NSInteger cookieCount=-1;
  [view getSiteCookieCount:^(NSInteger n,NSError *error){ if (!error) cookieCount=n; }];
  check(until(^BOOL{return cookieCount==1;},2),"persistent tab cookie count");
  phase=@"profiles";
  NCChromiumView *other=make(observer,@"/check",YES,@"");
  check(ready(other,@"Check") && other.profileCachePath.length==0 && [evaluate(other,@"document.cookie") isEqual:@""],"private tab separated from normal storage");
  [other executeJavaScript:@"localStorage.setItem('private','temporary');document.cookie='private=yes;path=/'"];
  check([evaluate(other,@"localStorage.getItem('private')") isEqual:@"temporary"],"private fixture can write ephemeral storage");
  phase=@"private shields";
  shieldsFixture(other,shields);
  phase=@"local document";
  NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                    [NSUUID.UUID.UUIDString stringByAppendingString:@" local.html"]];
  if ([@"<!doctype html><title>Local document</title>" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
    [other loadURL:[NSURL fileURLWithPath:path].absoluteString];
    check(ready(other,@"Local document"),"Chromium opens a local HTML document with a space in its name");
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  } else check(NO,"write test HTML document");
  phase=@"profiles";
  [other close];
  other=make(observer,@"/check",NO,NSUUID.UUID.UUIDString);
  check(ready(other,@"Check") && other.profileCachePath.length && ![other.profileCachePath isEqual:view.profileCachePath] &&
        [evaluate(other,@"document.cookie") isEqual:@""],"second normal profile isolated");
  phase=@"normal shields";
  shieldsFixture(other,shields);
  phase=@"profiles";
  NSUInteger before=frames;
  show(view);
  check(until(^BOOL{return frames>before;},2) && [evaluate(view,@"document.title") isEqual:@"Two"],"original tab presents a new frame after being hidden");
  NSDictionary *safety=inspect(other);
  __block BOOL slept=NO;
  [other requestResourceSleep:safety[@"token"] ?: @"" completion:^(BOOL closed){slept=closed;}];
  check(until(^BOOL{return slept;},4) && !other.browserReady && view.browserReady,"safe background tab sleep acknowledged by service");
  [other close];
  phase=@"extensions";
  NCExtensionsView *extensions=[[NCExtensionsView alloc] initWithFrame:NSMakeRect(0,0,1,1) profileIdentifier:@""];
  __block BOOL loaded=NO, answered=NO;
  extensions.onUpdate=^(NSDictionary<NSString *,id> *data,NSString *error){
    loaded = !error && [data[@"items"] isKindOfClass:NSArray.class]; answered=YES;
  };
  [view addSubview:extensions];
  check(until(^BOOL{return answered;},8) && loaded,"native extensions controller receives a real manager snapshot");
  [extensions close]; [extensions removeFromSuperview];
  spin(0.25);
  phase=@"rapid";
  // Switch out immediately, before CEF can acknowledge any of these creates.
  for (int i=0; i<6; ++i) {
    NCChromiumView *discarded=[[NCChromiumView alloc] initWithFrame:NSMakeRect(0,0,35,35) privateBrowsing:YES];
    [discarded loadURL:[base stringByAppendingString:@"/check"]];
    [view addSubview:discarded];
    [discarded close]; [discarded removeFromSuperview];
  }
  spin(0.55);
  BOOL titleOK=[evaluate(view,@"document.title") isEqual:@"Two"];
  if (NCChromiumRuntime.liveBrowserCount!=1 || !titleOK || ATSession.current.testHostPID!=pid)
    fprintf(stderr,"fixture tabs=%ld title=%d pid_ok=%d popup=%d disconnects=%zu\n",
        (long)NCChromiumRuntime.liveBrowserCount,titleOK,ATSession.current.testHostPID==pid,
        observer.popup!=nil,observer.disconnections);
  check(ATSession.current.testHostPID==pid && titleOK && NCChromiumRuntime.liveBrowserCount==1,
        "closing tabs during creation preserves active browser");
  if (isTestHost(pid) && kill(pid,SIGSTOP)==0) {
    stopped=pid;
    NSUInteger startTicks=ticks;
    __block int calls=0;
    __block BOOL cancelled=NO;
    [view evaluateJavaScript:@"document.title" completion:^(id value,NSError *error){
      ++calls; cancelled=error!=nil;
    }];
    [window setContentSize:NSMakeSize(760,520)];
    spin(0.45);
    check(ticks>=startTicks+5 && !calls,"native UI continues while host is suspended");
    if (isTestHost(pid)) kill(pid,SIGKILL);
    stopped=0;
    check(until(^BOOL{return observer.disconnections && cancelled;},4),"host death delivered to tab and pending request");
    check(!view.browserReady && [view.pageTitle isEqual:@"Two"] && [view.pageURL hasSuffix:@"/second"],"address and title survive interruption");
    spin(0.3);
    check(ATSession.current==nil,"no automatic navigation replay");
    auto start = NSProcessInfo.processInfo.systemUptime;
    [view reload];
    BOOL restored = until(^BOOL{return view.browserReady && !view.isLoading && [view.pageTitle isEqual:@"Two"];},20);
    fprintf(stderr,"retry=%.2fs replacement=%d callbacks=%d disconnects=%zu\n",
        NSProcessInfo.processInfo.systemUptime-start,ATSession.current.testHostPID,calls,observer.disconnections);
    check(restored && isTestHost(ATSession.current.testHostPID) &&
        ATSession.current.testHostPID != pid && calls==1,"explicit retry starts new host, completes request once");
    check(uiIsNative(),"recovery still leaves CEF out of the client");
  } else check(NO,"test service available for failure injection");
  check([evaluate(view,@"(()=>{document.cookie='restart=present;path=/;max-age=600';localStorage.setItem('fixture','saved');return document.cookie.includes('restart=present') && localStorage.getItem('fixture')==='saved'})()") boolValue],
        "persistent fixture saved before quitting");
}
#if ATLAS_CIRCUIT_PROBE
static BOOL circuitConfigurationValid(NSBundle *host) {
  NSBundle *client = NSBundle.mainBundle;
  NSNumber *port = [client objectForInfoDictionaryKey:@"AtlasTestCircuitSOCKSPort"];
  return [client.bundleIdentifier hasPrefix:@"test.local.atlas.isolated."] &&
      [host.bundleIdentifier isEqualToString:[client.bundleIdentifier stringByAppendingString:@".host"]] &&
      [[client objectForInfoDictionaryKey:@"AtlasTestRun"] isEqual:[host objectForInfoDictionaryKey:@"AtlasTestRun"]] &&
      [port isKindOfClass:NSNumber.class] && port.longLongValue >= 1024 && port.longLongValue <= 65535 &&
      [port isEqual:[host objectForInfoDictionaryKey:@"AtlasTestCircuitSOCKSPort"]];
}

static void circuitRequest(NSString *mode, int originPort) {
  BOOL online = [mode isEqual:@"online"];
  BOOL bypass = [mode isEqual:@"bypass"];
  NSString *host = bypass ? @"127.0.0.1" : @"atlas-circuit.invalid";
  NSString *path = online ? @"/check" : (bypass ? @"/direct" : @"/outage");
  base = [NSString stringWithFormat:@"http://%@:%d",host,originPort];
  Observer *observer = [Observer new];
  NCChromiumView *view = make(observer,path,YES,@"");
  BOOL finished = until(^BOOL{
    return observer.disconnections || observer.networkError ||
        (view.browserReady && !view.isLoading && [view.pageTitle isEqual:@"Atlas Circuit OK"]);
  },25);
  if (online) {
    check(finished && !observer.networkError && [view.pageTitle isEqual:@"Atlas Circuit OK"] &&
          [view.pageURL isEqual:[base stringByAppendingString:path]],"circuit loaded the expected private page");
  } else {
    // Require an actual SOCKS/proxy error or TCP closure during negotiation.
    // A timeout, local DNS failure, bad URL or a dead XPC host cannot pass.
    NSInteger code = observer.networkError;
    BOOL rejected = code == -120 || code == -121 || code == -130 || code == -186 ||
                    code == -100 || code == -101 || code == -103;
    check(finished && rejected && ![view.pageTitle isEqual:@"Atlas Circuit OK"],
          bypass ? "circuit rejected direct loopback navigation" : "circuit failed closed during outage");
  }
  check(view.browserReady && !observer.disconnections && isTestHost(ATSession.current.testHostPID) &&
        uiIsNative(),"disposable Chromium service stayed connected");
  [view close];
}
#endif

int main(int argc,char **argv) {
 @autoreleasepool {
  NSBundle *service = [NSBundle bundleWithPath:[NSBundle.mainBundle.bundlePath
      stringByAppendingPathComponent:@"Contents/XPCServices/AtlasHost.xpc"]];
  if ((argc!=3 && argc!=4) || !ATIdentifier([service objectForInfoDictionaryKey:@"AtlasTestRun"])) return 5;
#if ATLAS_CIRCUIT_PROBE
  if (argc != 4 || !circuitConfigurationValid(service)) return 5;
  NSString *mode = [NSString stringWithUTF8String:argv[3]];
  if (![@[@"online",@"offline",@"bypass"] containsObject:mode]) return 5;
  char *end = nullptr;
  long originPort = strtol(argv[1], &end, 10);
  if (*end != '\0' || originPort < 1024 || originPort > 65535) return 5;
#endif
  atexit(resumeStopped);
  base=[NSString stringWithFormat:@"http://127.0.0.1:%d",atoi(argv[1])];
  gpu=atoi(argv[2])!=0;
  [NCApplication sharedApplication];
  [NSUserDefaults.standardUserDefaults setVolatileDomain:@{@"Atlas.hardwareAcceleration":@(gpu)} forName:NSArgumentDomain];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  [NSApp finishLaunching];
  [NSTimer scheduledTimerWithTimeInterval:0.025 repeats:YES block:^(NSTimer *t){++ticks;}];
  [NSNotificationCenter.defaultCenter addObserverForName:@"ATTestPresent" object:nil queue:nil usingBlock:^(NSNotification *note){
    ++frames; lastPixel=[note.userInfo[@"pixel"] unsignedIntValue]; renderedWithMetal=[note.userInfo[@"metal"] boolValue];
    width=[note.userInfo[@"w"] unsignedIntegerValue]; height=[note.userInfo[@"h"] unsignedIntegerValue];
  }];
  window=[[NSWindow alloc] initWithContentRect:NSMakeRect(60,80,680,460) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskResizable
                                        backing:NSBackingStoreBuffered defer:NO];
  window.title=@"Meridian • Disposable isolation test";
  window.ignoresMouseEvents=YES;
#if ATLAS_CIRCUIT_PROBE
  circuitRequest(mode,(int)originPort);
#else
  if (argc==4 && !strcmp(argv[3],"orphan")) {
    Observer *observer=[Observer new];
    NCChromiumView *view=make(observer,@"/check",NO,@"");
    check(until(^BOOL{return view.browserReady && !view.isLoading;},18) && isTestHost(ATSession.current.testHostPID),
          "live host before abrupt native client exit");
    fprintf(stderr,"RESULT %zu failure(s)\n",failures);
    _exit(failures ? 1 : 0);
  }
  if (argc==4) reopen();
  else {
    BOOL shields=[[service objectForInfoDictionaryKey:@"AtlasTestShields"] boolValue];
    check(shields==[[NSBundle.mainBundle objectForInfoDictionaryKey:@"AtlasTestShields"] boolValue],
          "disposable host and probe agree on shields");
    fprintf(stderr, "fixture shields=%s\n", shields ? "on" : "off");
    run(shields);
  }
#endif
  [window orderOut:nil];
  __block NSInteger clean=0;
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL ok){if(ok) ++clean; else clean=-1;}];
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL ok){if(ok) ++clean; else clean=-1;}];
  check(until(^BOOL{return clean==2;},14),"coalesced shutdown with cookie flush");
  fprintf(stderr,"RESULT %zu failure(s)\n",failures);
  return failures ? 1 : 0;
 }
}
