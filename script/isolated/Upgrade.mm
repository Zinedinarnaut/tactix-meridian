// Run the same generated pages with the pre-XPC bridge, then the current
// bridge. Only the injectable test build can run this fixture.
#import "ChromiumBridge.h"
#include <sys/stat.h>
#ifndef ATLAS_ISOLATION_TEST
#error Disposable upgrade test only
#endif

static bool waitFor(BOOL (^ready)()) {
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:18];
  while (!ready() && end.timeIntervalSinceNow > 0) {
    @autoreleasepool {
      NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
        untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01] inMode:NSDefaultRunLoopMode dequeue:YES];
      if (event && event.type != NSEventTypeKeyDown && event.type != NSEventTypeKeyUp) [NSApp sendEvent:event];
      [NSApp updateWindows];
    }
  }
  return ready();
}

int main(int argc, char **argv) {
 @autoreleasepool {
  NSString *run = [NSBundle.mainBundle objectForInfoDictionaryKey:@"AtlasTestRun"];
  if (argc != 2 || ![[NSUUID alloc] initWithUUIDString:run] || run.length != 36 ||
      ![NSBundle.mainBundle.bundleIdentifier hasPrefix:@"test.local.atlas."]) return 2;
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"atlas-test-" stringByAppendingString:run]];
#ifdef LEGACY
  if (![NSProcessInfo.processInfo.environment[@"NATIVE_CHROME_USER_DATA_DIR"] isEqual:root] ||
      ![NSProcessInfo.processInfo.environment[@"NATIVE_CHROME_TESTING"] isEqual:@"1"]) return 3;
#endif
  [NCApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  [NSApp finishLaunching];
  NSString *address = [NSString stringWithFormat:@"http://127.0.0.1:%d/check",atoi(argv[1])];
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(50,50,600,380)
      styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  window.ignoresMouseEvents = YES;
  window.releasedWhenClosed = NO;
  window.contentView = [[NSView alloc] initWithFrame:NSMakeRect(0,0,600,380)];
  [window orderFront:nil];
  NSArray *profiles = @[@"", @"773D6BE2-3910-465C-BD8F-38EA42454B86", @""];
  NSMutableArray<NCChromiumView *> *tabs = [NSMutableArray array];
  for (int index=0; index<3; ++index) @autoreleasepool {
    BOOL ephemeral = index == 2;
    NCChromiumView *view = [[NCChromiumView alloc] initWithFrame:window.contentView.bounds
                          privateBrowsing:ephemeral profileIdentifier:profiles[index]];
    [view loadURL:address];
    [window.contentView addSubview:view];
    if (!waitFor(^BOOL{ return view.browserReady && !view.isLoading && [view.pageTitle isEqual:@"Check"]; })) return 4;
    NSString *directory = index ? [@"AtlasProfile-" stringByAppendingString:[profiles[index] lowercaseString]] : @"Default";
    // Foundation may abbreviate /private/var to /var. Test the actual directories.
    struct stat expected = {}, actual = {};
    if (ephemeral ? view.profileCachePath.length != 0 :
        stat([root stringByAppendingPathComponent:directory].fileSystemRepresentation, &expected) != 0 ||
        stat(view.profileCachePath.fileSystemRepresentation, &actual) != 0 ||
        actual.st_ino != expected.st_ino || actual.st_dev != expected.st_dev) return 5;
#ifdef LEGACY
    NSString *script = [NSString stringWithFormat:
      @"(()=>{document.cookie='atlasFixture=%d;path=/;max-age=600';localStorage.setItem('mode','%d');return true})()",index,index];
#else
    NSString *script = ephemeral ? @"document.cookie==='' && localStorage.length===0" :
      [NSString stringWithFormat:@"document.cookie==='atlasFixture=%d' && localStorage.getItem('mode')==='%d'",index,index];
#endif
    __block BOOL done=NO, success=NO;
    [view evaluateJavaScript:script completion:^(id value,NSError *error) {
      success = !error && [value boolValue]; done = YES;
    }];
    if (!waitFor(^BOOL{return done;}) || !success) return 6;
    fprintf(stderr,"PASS generated profile %d\n",index);
    [tabs addObject:view];
  }
  __block int closed = 0;
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL ok){closed=ok ? 1 : -1;}];
  bool answered = waitFor(^BOOL{ return closed != 0; });
  [tabs removeAllObjects];
  return answered ? (closed == 1 ? 0 : 7) : 8;
 }
}
