// Standalone CEF test target. This TU never links into Atlas.
#define ATLAS_NATIVE_ACTION_TESTS 1
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"
#include "../../Sources/ChromiumBridge/ChromiumBridge.mm"
#pragma clang diagnostic pop

namespace {
NSWindow *window;
NCChromiumView *tab;
NCExtensionsView *manager;
NSString *root;
NSString *origin;
NSPasteboard *board;
int requested = 0, menus = 0, failures = 0;
bool finished = false;

void Check(bool condition, const char *message) {
  fprintf(stderr,"%s %s\n",condition ? "PASS" : "FAIL",message);
  if (!condition) ++failures;
}
void Finish() {
  if (finished) return;
  finished = true;
  [manager close]; [tab close];
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL clean) {
    Check(clean && !NCChromiumRuntime.liveBrowserCount, "clean shutdown with no outstanding CEF hosts");
    [board releaseGlobally];
    exit(failures ? 1 : 0);
  }];
}
void After(int milliseconds, void (^block)()) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, milliseconds * NSEC_PER_MSEC),dispatch_get_main_queue(),block);
}

// Only the destination chooser differs from the shipping BrowserClient.
// These two loopback attachments can only land inside this run's temporary root.
class FixtureDownloadClient final : public BrowserClient {
public:
  explicit FixtureDownloadClient(NCChromiumView *view) : BrowserClient(view) {}
  bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item, const CefString&,
                        CefRefPtr<CefBeforeDownloadCallback> callback) override {
    NSString *source=NS(item->GetURL());
    NSString *name=nil;
    for (NSString *file in @[@"complete.txt", @"cancel.txt"]) {
      if ([source isEqual:[origin stringByAppendingFormat:@"/%@",file]]) name=file;
    }
    if (!name) { Check(false,"unexpected fixture download"); return true; }
    NSString *path=[[root stringByAppendingPathComponent:@"received"] stringByAppendingPathComponent:name];
    callback->Continue(CS(path),false);
    return true;
  }
};
}

@interface NCChromiumView (FixtureDownloads)
- (BOOL)mountTransferFixtureIn:(NSView *)parent;
- (void)startTransferFixture:(NSString *)name;
@end
@implementation NCChromiumView (FixtureDownloads)
- (BOOL)mountTransferFixtureIn:(NSView *)parent {
  if (_client || !self.privateBrowsing || !IsEngineSmoke()) return NO;
  auto context=ProfileContext(@"",YES,nil);
  if (!context || !context->GetCachePath().empty()) return NO;
  _creating=YES;
  [gViews addObject:self];
  [parent addSubview:self];
  _client=new FixtureDownloadClient(self);
  CefWindowInfo info;
  info.SetAsChild((__bridge void *)self,CefRect(0,0,640,480));
  info.runtime_style=CEF_RUNTIME_STYLE_ALLOY;
  if (!CefBrowserHost::CreateBrowser(info,_client,"about:blank",CefBrowserSettings(),nullptr,context)) {
    _client->creationFailed(); _creating=NO; return NO;
  }
  return YES;
}
- (void)startTransferFixture:(NSString *)name {
  _client->browser()->GetHost()->StartDownload(CS([origin stringByAppendingFormat:@"/%@",name]));
}
@end

@interface TransferWitness : NSObject <NCChromiumViewDelegate>
@end
@implementation TransferWitness {
  enum { downloading, pausing, paused, resuming, completing, secondTransfer, cancelling, done } _phase;
  NSInteger _identifier;
  NSInteger _receivedAtResume;
}
- (void)chromiumView:(NCChromiumView *)view didUpdateDownload:(NSDictionary<NSString *,id> *)item {
  if (finished || _phase==done || view!=tab) return;
  const NSInteger identifier=[item[@"id"] integerValue], bytes=[item[@"receivedBytes"] integerValue];
  const BOOL active=[item[@"inProgress"] boolValue], isPaused=[item[@"paused"] boolValue];
  if ([item[@"interrupted"] boolValue]) { Check(false,"uninterrupted loopback transfer"); Finish();return; }
  if (_phase==downloading && active && bytes>0) {
    _identifier=identifier; _phase=pausing;
    Check(bytes < 128*16384 && [item[@"totalBytes"] integerValue]==128*16384,"in-progress bytes and total reported");
    Check(![view pauseDownload:-1] && ![view resumeDownload:NSIntegerMax],"unknown download IDs rejected");
    Check([view pauseDownload:identifier],"pause dispatched to a live download");
  } else if (_phase==pausing && identifier==_identifier && isPaused) {
    _phase=paused;
    Check(active,"Chromium acknowledges pause while transfer is active");
    After(650,^{
      if (finished || self->_phase!=paused) return;
      self->_phase=resuming;
      self->_receivedAtResume=bytes;
      Check([view resumeDownload:identifier],"resume dispatched to paused download");
    });
  } else if (_phase==resuming && identifier==_identifier && active && !isPaused && bytes>_receivedAtResume) {
    _phase=completing;
    Check(true,"Chromium acknowledges resume and reports more bytes");
  } else if ([item[@"complete"] boolValue]) {
    Check(_phase==completing && identifier==_identifier && !active && !isPaused,"resumed transfer completes");
    NSString *path=[root stringByAppendingPathComponent:@"received/complete.txt"];
    Check([[item[@"path"] stringByResolvingSymlinksInPath] isEqual:path.stringByResolvingSymlinksInPath],
          "completed path matches the disposable destination");
    NSData *data=[NSData dataWithContentsOfFile:path];
    BOOL exact=data.length==128*16384 && bytes==128*16384;
    const uint8_t *contents=static_cast<const uint8_t *>(data.bytes);
    for (NSUInteger i=0; exact && i<data.length; ++i) exact=contents[i]==65+(i/16384)%26;
    Check(exact,"all 2,097,152 downloaded bytes match generated payload");
    Check(![view cancelDownload:identifier],"completed download no longer accepts controls");
    _phase=secondTransfer;
    [view startTransferFixture:@"cancel.txt"];
  } else if (_phase==secondTransfer && identifier!=_identifier && active && bytes>0) {
    _identifier=identifier; _phase=cancelling;
    Check([view cancelDownload:identifier],"cancel dispatched to second live download");
  } else if (_phase==cancelling && identifier==_identifier && [item[@"cancelled"] boolValue]) {
    _phase=done;
    Check(!active && bytes<128*16384,"Chromium acknowledges cancellation before completion");
    Check(![view resumeDownload:identifier],"cancelled transfer no longer accepts controls");
    After(350,^{
      Check(![NSFileManager.defaultManager fileExistsAtPath:[root stringByAppendingPathComponent:@"received/cancel.txt"]],
            "cancelled transfer never publishes a completed file");
      Finish();
    });
  }
}
@end

namespace {
TransferWitness *witness;
void StartDownloads(int retries) {
  if (!tab.browserReady) {
    if (retries>0) {After(100,^{StartDownloads(retries-1);});return;}
    Check(false,"transfer browser ready"); Finish();return;
  }
  [tab startTransferFixture:@"complete.txt"];
}
void BeginDownloads() {
  [tab close]; [tab removeFromSuperview];
  tab=[[NCChromiumView alloc] initWithFrame:window.contentView.bounds privateBrowsing:YES];
  witness=[TransferWitness new];
  tab.delegate=witness;
  if (![tab mountTransferFixtureIn:window.contentView]) { Check(false,"transfer browser mounted"); Finish();return; }
  StartDownloads(100);
}
NSPasteboard *FixtureImagePasteboard() { return board; }
bool HandleFixtureImageMenu(CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model,
                            CefRefPtr<CefRunContextMenuCallback> callback) {
  ++menus;
  Check(params->GetMediaType()==CM_MEDIATYPE_IMAGE && model->GetIndexOf(kCopyImageCommand)>=0
        && model->GetIndexOf(kSaveImageCommand)>=0 && model->GetIndexOf(kCopyImageAddressCommand)>=0,
        "real image hit test has copy, address and save actions");
  if (model->GetIndexOf(requested)>=0) callback->Continue(requested,EVENTFLAG_NONE);
  else callback->Cancel();
  return true;
}
void ClickImage(int x, int command) {
  requested=command;
  [window makeKeyAndOrderFront:nil];
  [tab layoutSubtreeIfNeeded]; [tab focusPage];
  NSPoint point=[tab convertPoint:NSMakePoint(x,40) toView:nil];
  for (NSNumber *type in @[@(NSEventTypeRightMouseDown),@(NSEventTypeRightMouseUp)]) {
    NSEvent *event=[NSEvent mouseEventWithType:(NSEventType)type.integerValue location:point modifierFlags:0
       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
       eventNumber:0 clickCount:1 pressure:1];
    [NSApp sendEvent:event];
  }
}
void CheckImage(int x, void (^done)()) {
  [board clearContents];
  ClickImage(x,kCopyImageCommand);
  After(650,^{
    NSData *png=[board dataForType:NSPasteboardTypePNG];
    NSBitmapImageRep *image=png ? [NSBitmapImageRep imageRepWithData:png] : nil;
    Check(image.pixelsWide==12 && image.pixelsHigh==14, "copy provides original PNG pixels on isolated pasteboard");
    if (window.attachedSheet) [window endSheet:window.attachedSheet];
    done();
  });
}
void CheckActions(int retries) {
  if (!tab.browserReady || tab.isLoading || ![tab.pageTitle isEqual:@"Ready"]) {
    if (retries>0) { After(100,^{ CheckActions(retries-1); }); return; }
    Check(false,"fixture loaded"); Finish(); return;
  }
  ClickImage(40,kCopyImageAddressCommand);
  After(500,^{
    Check([[board stringForType:NSPasteboardTypeString] isEqual:[origin stringByAppendingString:@"/image.png"]],
          "copy address targets the clicked image");
    CheckImage(40,^{
      CheckImage(140,^{
        CheckImage(240,^{
          ClickImage(40,kSaveImageCommand);
          After(1500,^{
            BOOL panelVisible = NO;
            for (NSWindow *w in NSApp.windows) if ([w isKindOfClass:NSSavePanel.class] && w.isVisible) {
              [(NSSavePanel *)w cancel:nil]; panelVisible=YES;
            }
            Check(panelVisible,"save image as starts native save panel");
            Check(menus==5,"all five native context menus arrived");
            After(500,^{ BeginDownloads(); });
          });
        });
      });
    });
  });
}
void BeginImages() {
  NSBitmapImageRep *image=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nil pixelsWide:12 pixelsHigh:14
    bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
    bytesPerRow:0 bitsPerPixel:0];
  memset(image.bitmapData,255,image.bytesPerRow*image.pixelsHigh);
  NSData *png=[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  [png writeToFile:[root stringByAppendingString:@"/public/image.png"] atomically:YES];
  NSString *html=[NSString stringWithFormat:@"<!doctype html><style>body{margin:0}img{width:100px;height:100px}</style>"
    @"<img src='/image.png'><img src='data:image/png;base64,%@'><img id='blobimg'><script>"
    @"fetch('/image.png').then(r=>r.blob()).then(b=>{blobimg.onload=()=>document.title='Ready';blobimg.src=URL.createObjectURL(b)})</script>",[png base64EncodedStringWithOptions:0]];
  [html writeToFile:[root stringByAppendingString:@"/public/index.html"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  tab=[[NCChromiumView alloc] initWithFrame:window.contentView.bounds privateBrowsing:YES];
  [tab loadURL:[origin stringByAppendingString:@"/index.html"]];
  [window.contentView addSubview:tab];
  After(400,^{CheckActions(60);});
}
void CheckOtherProfile() {
  manager=[[NCExtensionsView alloc] initWithFrame:CGRectZero profileIdentifier:@"a1111111-1111-4111-8111-111111111111"];
  manager.onUpdate=^(NSDictionary *state,NSString *error){
    // --load-extension supplies a separate copy of the fixture to every
    // profile. Enabling Developer mode in A must not change B's setting.
    Check(!error && state && [state[@"items"] count]==1 && ![state[@"inDeveloperMode"] boolValue],
          "new profile's extension preferences remain isolated");
    [manager removeFromSuperview];
    BeginImages();
  };
  [window.contentView addSubview:manager];
}
void BeginExtensions() {
  manager=[[NCExtensionsView alloc] initWithFrame:CGRectZero profileIdentifier:@""];
  __block int step=0;
  manager.onUpdate=^(NSDictionary *state,NSString *error) {
    if (error || [state[@"items"] count]!=1) {Check(false,"read generated extension"); Finish();return;}
    NSDictionary *item=state[@"items"][0];
    NSString *identifier=item[@"id"];
    for (NSWindow *w in NSApp.windows)
      if (w!=window && w.isVisible && w.alphaValue>0) Check(false,"manager does not display Chromium UI");
    switch (step++) {
      case 0: Check([item[@"name"] isEqual:@"Atlas disposable sample"],"native manager reads generated extension"); [manager setDeveloperMode:YES]; break;
      case 1: Check([state[@"inDeveloperMode"] boolValue],"developer controls enabled"); [manager setExtensionEnabled:NO identifier:identifier]; break;
      case 2: Check(![item[@"enabled"] boolValue],"disable extension"); [manager setExtensionEnabled:YES identifier:identifier]; break;
      case 3: Check([item[@"enabled"] boolValue],"enable extension"); [manager reloadExtension:identifier]; break;
      case 4: Check([item[@"enabled"] boolValue],"reload extension"); [manager removeFromSuperview]; CheckOtherProfile(); break;
    }
  };
  [window.contentView addSubview:manager];
}
}

int main() {
  @autoreleasepool {
    root=NSProcessInfo.processInfo.environment[@"ATLAS_FIXTURE_ROOT"];
    if (!IsEngineSmoke() || ![root hasPrefix:@"/tmp/atlas-browser-actions."] ||
        ![NSProcessInfo.processInfo.environment[@"NATIVE_CHROME_USER_DATA_DIR"] isEqual:[root stringByAppendingString:@"/Profile"]]) return 2;
    origin=[NSString stringWithContentsOfFile:[root stringByAppendingString:@"/origin"] encoding:NSUTF8StringEncoding error:nil];
    if (![origin hasPrefix:@"http://127.0.0.1:"]) return 2;
    [NCApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    board=[NSPasteboard pasteboardWithUniqueName];
    dispatch_async(dispatch_get_main_queue(),^{
      if (![NCChromiumRuntime start]) { Check(false,"CEF starts"); Finish(); return; }
      bool gpuOff=CefCommandLine::GetGlobalCommandLine()->HasSwitch("disable-gpu");
      if (getenv("ATLAS_FIXTURE_SOFTWARE")) {
        Check(gpuOff,"disabling acceleration reaches Chromium on startup");
        Finish(); return;
      }
      Check(!gpuOff,"default startup permits supported hardware acceleration");
      window=[[NSWindow alloc] initWithContentRect:NSMakeRect(170,190,860,600) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
      [window makeKeyAndOrderFront:nil]; BeginExtensions();
    });
    After(60000,^{ Check(false,"test timeout"); Finish(); });
    [NSApp run];
  }
}
