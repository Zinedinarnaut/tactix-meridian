#import "ChromiumBridge.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"

class NativeManagerEvaluation : public CefDevToolsMessageObserver {
public:
  NativeManagerEvaluation(CefRefPtr<CefBrowser> browser, NSString *expression, void (^completion)(id, NSError *)) : browser_(browser), completion_([completion copy]) {
    static int next = 400000; message_ = ++next;
    registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
    auto params=CefDictionaryValue::Create();
    params->SetString("expression",expression.UTF8String); params->SetBool("returnByValue",true); params->SetBool("awaitPromise",true); params->SetBool("userGesture",true); params->SetDouble("timeout",10000);
    browser->GetHost()->ExecuteDevToolsMethod(message_,"Runtime.evaluate",params);
  }
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>,int message_id,bool success,const void *result,size_t size) override {
    if(message_id!=message_) return;
    CefRefPtr<NativeManagerEvaluation> self(this);
    NSData *data=[NSData dataWithBytes:result length:size];
    NSDictionary *json=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    id value=json[@"result"][@"value"] ?: NSNull.null;
    NSString *description=json[@"exceptionDetails"][@"exception"][@"description"] ?: @"Synthetic extension-manager evaluation failed.";
    NSError *error=(!success || json[@"exceptionDetails"]) ? [NSError errorWithDomain:@"ExtensionFixture" code:1 userInfo:@{NSLocalizedDescriptionKey:description}] : nil;
    registration_=nullptr; browser_=nullptr;
    completion_(value,error);
  }
private:
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> registration_;
  void (^completion_)(id, NSError *);
  int message_;
  IMPLEMENT_REFCOUNTING(NativeManagerEvaluation);
};
CefRefPtr<CefBrowser> FindNativeManager(NSString *cachePath) {
  for(int identifier=1;identifier<256;identifier++) {
    auto browser=CefBrowserHost::GetBrowserByIdentifier(identifier);
    if(browser && browser->GetHost()->GetRuntimeStyle()==CEF_RUNTIME_STYLE_CHROME &&
       browser->GetHost()->GetRequestContext()->GetCachePath().ToString()==cachePath.UTF8String) return browser;
  }
  return nullptr;
}
CefRefPtr<CefBrowser> FindEmbeddedBrowser(NSString *cachePath) {
  for(int identifier=1;identifier<256;identifier++) {
    auto browser=CefBrowserHost::GetBrowserByIdentifier(identifier);
    if(browser && browser->GetHost()->GetRuntimeStyle()==CEF_RUNTIME_STYLE_ALLOY &&
       browser->GetHost()->GetRequestContext()->GetCachePath().ToString()==cachePath.UTF8String) return browser;
  }
  return nullptr;
}
void EvaluateManager(CefRefPtr<CefBrowser> browser,NSString *expression,void (^completion)(id,NSError *)) {
  CefRefPtr<NativeManagerEvaluation> evaluation=new NativeManagerEvaluation(browser,expression,completion);
}

@interface EngineSmoke : NSObject <NSApplicationDelegate, NCChromiumViewDelegate>
@property(strong) NSWindow *window;
@property(strong) NCChromiumView *first;
@property(strong) NCChromiumView *second;
@property NSInteger stage;
@property NSInteger failures;
@property(copy) NSString *origin;
@property BOOL sawNetworkLoading;
@property NSInteger assistanceCount;
@property NSInteger sensitiveDenials;
@property BOOL expectingSensitiveDenial;
@property(copy) NSString *lastAssistanceKind;
@property(copy) NSString *lastAssistanceText;
@property BOOL lastAssistanceEditable;
@property(strong) NCChromiumView *profileA;
@property(strong) NCChromiumView *profileB;
@property(strong) NCChromiumView *profilePrivate;
@property(strong) NCChromiumView *profilePopup;
@property BOOL profilePopupClosed;
@property BOOL keepFixtureProfile;
@property BOOL reopenProfileFixture;
@property BOOL finishing;
@property(copy) NSString *fixtureExtensionID;
@property BOOL manualExtensionFixture;
@property BOOL applicationQuitFixture;
@property BOOL terminationPending;
@end
@implementation EngineSmoke
- (void)check:(BOOL)condition label:(NSString *)label {
  fprintf(stderr, "%s %s\n", condition ? "PASS" : "FAIL", label.UTF8String);
  if (!condition) self.failures++;
}
- (void)finish {
  if(self.finishing) return;
  self.finishing=YES;
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL clean) {
    [self check:clean && !NCChromiumRuntime.isStarted && NCChromiumRuntime.liveBrowserCount==0 label:@"runtime shutdown drains native browser lifetimes before unloading Chromium"];
    if (!self.keepFixtureProfile) [[NSFileManager defaultManager] removeItemAtPath:NSProcessInfo.processInfo.environment[@"NATIVE_CHROME_USER_DATA_DIR"] error:nil];
    fprintf(stderr, "ENGINE_SMOKE_%s\n", self.failures == 0 ? "PASS" : "FAIL");
    [NSApp terminate:nil];
  }];
}
- (void)waitForBrowser:(NCChromiumView *)view attempts:(NSInteger)attempts completion:(void (^)(void))completion {
  if(view.browserReady && !view.isLoading && [view.pageTitle isEqual:@"Fixture"]) { completion(); return; }
  if(attempts==0) {
    fprintf(stderr,"Synthetic page deadline: ready=%d loading=%d title=%s url=%s\n",view.browserReady,view.isLoading,view.pageTitle.UTF8String,view.pageURL.UTF8String);
    [self check:NO label:@"profile fixture browser loads before its deadline"]; [self finish]; return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
    [self waitForBrowser:view attempts:attempts-1 completion:completion];
  });
}
- (void)waitForExtensions:(NCChromiumView *)view attempts:(NSInteger)attempts completion:(void (^)(void))completion {
  if(attempts==0) { [self check:NO label:@"native extension manager loads before its deadline"]; [self finish]; return; }
  if(view.browserReady && !view.isLoading) {
    [view evaluateJavaScript:@"location.href" completion:^(id url,NSError *error) {
      if(error==nil && [url isKindOfClass:NSString.class] && [url hasPrefix:@"chrome://extensions"]) { completion(); return; }
      // Some Chrome WebUI pages cannot be the initial URL during host creation.
      // Retry only while the fully created host is idle, then inspect the renderer.
      [view openExtensionsManager];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        [self waitForExtensions:view attempts:attempts-1 completion:completion];
      });
    }];
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
    [self waitForExtensions:view attempts:attempts-1 completion:completion];
  });
}
- (void)runExtensionsSmoke {
  NSString *a=@"a1111111-1111-4111-8111-111111111111", *b=@"b2222222-2222-4222-8222-222222222222";
  self.profileA=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO profileIdentifier:a];
  self.profileB=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO profileIdentifier:b];
  self.profilePrivate=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:YES profileIdentifier:a];
  [self check:![self.profilePrivate openExtensionsManager] && self.profilePrivate.pageURL.length==0 label:@"private browsing refuses the trusted extension-manager entry point"];
  [self.profilePrivate loadURL:[self.origin stringByAppendingString:@"/extension-private"]];
  [self check:[self.profileA openExtensionsManager] && [self.profileB openExtensionsManager] label:@"extension management opens the real Chromium page in each selected normal profile"];
  for(NCChromiumView *view in @[self.profileA,self.profileB,self.profilePrivate]) {
    view.delegate=self; [self.window.contentView addSubview:view];
  }
  [self waitForExtensions:self.profileA attempts:80 completion:^{
    NSString *inspect=@"(async()=>{for(let i=0;i<100;i++){const m=document.querySelector('extensions-manager');if(m?.shadowRoot&&globalThis.chrome?.developerPrivate){if(m.whenPageInitializedForTest)await m.whenPageInitializedForTest();const p=await chrome.developerPrivate.getProfileConfiguration();const items=await chrome.developerPrivate.getExtensionsInfo({includeDisabled:true,includeTerminated:true});return {manager:true,canLoadUnpacked:p.canLoadUnpacked,devMode:p.inDeveloperMode,list:Array.isArray(items),load:typeof chrome.developerPrivate.loadUnpacked==='function',enable:typeof chrome.management.setEnabled==='function',remove:typeof chrome.management.uninstall==='function',toolbar:!!m.shadowRoot.querySelector('extensions-toolbar')}}await new Promise(r=>setTimeout(r,40))}return {manager:false,url:location.href,title:document.title,body:document.body?.innerText?.slice(0,350),hasElement:!!document.querySelector('extensions-manager'),api:typeof globalThis.chrome?.developerPrivate,tags:Array.from(document.body?.children??[]).map(e=>e.tagName)}})()";
    [self.profileA evaluateJavaScript:inspect completion:^(id first,NSError *firstError) {
      BOOL valid=firstError==nil && [first isKindOfClass:NSDictionary.class];
      if(!valid || ![first[@"manager"] boolValue]) fprintf(stderr,"Synthetic extension manager diagnostic: %s\n",[(firstError.localizedDescription ?: [first description]) UTF8String]);
      [self check:valid && [first[@"manager"] boolValue] && [first[@"list"] boolValue] && [first[@"toolbar"] boolValue] label:@"Chromium extension WebUI initializes its real native profile and extension-list APIs"];
      [self check:valid && [first[@"canLoadUnpacked"] boolValue] && [first[@"load"] boolValue] && [first[@"enable"] boolValue] && [first[@"remove"] boolValue] label:@"the engine exposes Load unpacked, enable/disable and remove capabilities without a fabricated manager"];
      if(!valid || ![first[@"manager"] boolValue]) { [self finish]; return; }
      [self.profileA evaluateJavaScript:@"(async()=>{await chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:true});const m=document.querySelector('extensions-manager');for(let i=0;i<60;i++){const p=await chrome.developerPrivate.getProfileConfiguration();const t=m.shadowRoot.querySelector('extensions-toolbar');const button=t?.shadowRoot?.querySelector('#loadUnpacked');if(p.inDeveloperMode&&button&&!button.disabled&&button.getBoundingClientRect().height>0)return true;await new Promise(r=>setTimeout(r,30))}return false})()" completion:^(id loaded,NSError *loadError) {
        [self check:loadError==nil && [loaded boolValue] label:@"native developer mode reveals an enabled Load unpacked action"];
        [self waitForExtensions:self.profileB attempts:80 completion:^{
          [self.profileB evaluateJavaScript:inspect completion:^(id second,NSError *secondError) {
            [self check:secondError==nil && [second isKindOfClass:NSDictionary.class] && [second[@"manager"] boolValue] && ![second[@"devMode"] boolValue] && ![self.profileA.profileCachePath isEqual:self.profileB.profileCachePath] label:@"extension-manager preferences remain isolated in a different browser profile"];
            [self.profileA evaluateJavaScript:@"chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:false}).then(()=>true)" completion:^(id ignored,NSError *resetError) {
              [self check:resetError==nil label:@"the synthetic extension-manager preference is restored without installing any extension"];
              [self finish];
            }];
          }];
        }];
      }];
    }];
  }];
}
- (void)runNativeExtensionsProbe {
  self.profileA=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO];
  self.profileB=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO profileIdentifier:@"b2222222-2222-4222-8222-222222222222"];
  self.profilePrivate=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:YES];
  [self.profileA loadURL:[self.origin stringByAppendingString:@"/profile"]];
  [self.profileB loadURL:[self.origin stringByAppendingString:@"/profile"]];
  [self.profilePrivate loadURL:[self.origin stringByAppendingString:@"/profile"]];
  for(NCChromiumView *view in @[self.profileA,self.profileB,self.profilePrivate]) [self.window.contentView addSubview:view];
  [self waitForBrowser:self.profileA attempts:80 completion:^{
    [self check:[NCChromiumRuntime openExtensionsWithProfileIdentifier:@""] && [NCChromiumRuntime openExtensionsWithProfileIdentifier:@""] label:@"production extension-manager entry coalesces duplicate creation for the same normal profile"];
    [self waitForNativeManager:self.profileA.profileCachePath attempts:80 completion:^(CefRefPtr<CefBrowser> browser) {
      NSString *inspect=@"(async()=>{for(let i=0;i<100;i++){const m=document.querySelector('extensions-manager');if(m?.shadowRoot&&globalThis.chrome?.developerPrivate){if(m.whenPageInitializedForTest)await m.whenPageInitializedForTest();const p=await chrome.developerPrivate.getProfileConfiguration();const items=await chrome.developerPrivate.getExtensionsInfo({includeDisabled:true,includeTerminated:true});const fixture=items.find(x=>x.name==='Atlas Synthetic Extension');return {url:location.href,manager:true,canLoadUnpacked:p.canLoadUnpacked,list:Array.isArray(items),devMode:p.inDeveloperMode,fixture:fixture?.id??null}}await new Promise(r=>setTimeout(r,40))}return {url:location.href,manager:false}})()";
      if(self.manualExtensionFixture) fprintf(stderr,"EXTENSION_PICKER_READY use native Developer mode and Load unpacked for the generated fixture directory\n");
      [self waitForFixtureExtension:browser inspect:inspect attempts:self.manualExtensionFixture?900:0 completion:^(id result,NSError *error) {
        BOOL valid=error==nil && [result isKindOfClass:NSDictionary.class];
        fprintf(stderr,"Synthetic native manager capabilities: manager=%d load=%d list=%d fixture=%d\n",[result[@"manager"] boolValue],[result[@"canLoadUnpacked"] boolValue],[result[@"list"] boolValue],[result[@"fixture"] isKindOfClass:NSString.class]);
        [self check:valid && [result[@"manager"] boolValue] && [result[@"canLoadUnpacked"] boolValue] && [result[@"list"] boolValue] label:@"production Chrome-style manager initializes real extension profile/list/load APIs"];
        self.fixtureExtensionID=[result[@"fixture"] isKindOfClass:NSString.class] ? result[@"fixture"] : nil;
        [self check:self.fixtureExtensionID.length==32 label:self.manualExtensionFixture?@"generated localhost-only Manifest V3 extension is installed through native Load unpacked":@"generated localhost-only Manifest V3 extension is installed by the isolated test launch"];
        if(!self.fixtureExtensionID) { [self finish]; return; }
        [self.profileA reload];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        [self.profileA evaluateJavaScript:@"document.documentElement.dataset.atlasExtensionFixture==='active'" completion:^(id active,NSError *contentError) {
          [self check:contentError==nil && [active boolValue] label:@"the generated extension content script executes in a real embedded Alloy page"];
          EvaluateManager(browser,@"(async()=>{await chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:true});const m=document.querySelector('extensions-manager');for(let i=0;i<60;i++){const p=await chrome.developerPrivate.getProfileConfiguration();const t=m.shadowRoot.querySelector('extensions-toolbar');const b=t?.shadowRoot?.querySelector('#loadUnpacked');if(p.inDeveloperMode&&b&&!b.disabled&&b.getBoundingClientRect().height>0)return true;await new Promise(r=>setTimeout(r,30))}return false})()",^(id unpacked,NSError *loadError) {
            [self check:loadError==nil && [unpacked boolValue] label:@"production native manager displays an enabled Load unpacked action"];
            [self verifyExtensionIsolationAndToggle:browser inspect:inspect];
          });
        }];
        });
      }];
    }];
  }];
}
- (void)waitForFixtureExtension:(CefRefPtr<CefBrowser>)browser inspect:(NSString *)inspect attempts:(NSInteger)attempts completion:(void (^)(id,NSError *))completion {
  EvaluateManager(browser,inspect,^(id result,NSError *error) {
    if(error==nil && [result isKindOfClass:NSDictionary.class] && [result[@"fixture"] isKindOfClass:NSString.class]) { completion(result,nil); return; }
    if(attempts==0) { completion(result,error); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ [self waitForFixtureExtension:browser inspect:inspect attempts:attempts-1 completion:completion]; });
  });
}
- (void)waitForNativeManager:(NSString *)path attempts:(NSInteger)attempts completion:(void (^)(CefRefPtr<CefBrowser>))completion {
  auto browser=FindNativeManager(path);
  if(browser && !browser->IsLoading()) { completion(browser); return; }
  if(attempts==0) { [self check:NO label:@"tracked native manager loads before its deadline"]; [self finish]; return; }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ [self waitForNativeManager:path attempts:attempts-1 completion:completion]; });
}
- (void)waitForNativeManagerClosed:(NSString *)path attempts:(NSInteger)attempts completion:(void (^)(void))completion {
  if(!FindNativeManager(path) && NCChromiumRuntime.liveBrowserCount==1) { completion(); return; }
  if(attempts==0) { [self check:NO label:@"native manager acknowledges close before application Quit"]; [self finish]; return; }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ [self waitForNativeManagerClosed:path attempts:attempts-1 completion:completion]; });
}
- (void)runApplicationQuitSmoke {
  self.profileA=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO];
  [self.profileA loadURL:[self.origin stringByAppendingString:@"/profile"]];
  [self.window.contentView addSubview:self.profileA];
  [self waitForBrowser:self.profileA attempts:80 completion:^{
    NSString *path=self.profileA.profileCachePath;
    [self check:[NCChromiumRuntime openExtensionsWithProfileIdentifier:@""] label:@"application Quit regression opens the production native extension manager"];
    [self waitForNativeManager:path attempts:80 completion:^(CefRefPtr<CefBrowser> manager) {
      EvaluateManager(manager,@"(async()=>{for(let i=0;i<100;i++){if(document.querySelector('extensions-manager'))return true;await new Promise(r=>setTimeout(r,40))}return false})()",^(id ready,NSError *error) {
        [self check:error==nil && [ready boolValue] label:@"native manager is initialized before close-and-Quit regression"];
        manager->GetHost()->CloseBrowser(true);
        [self waitForNativeManagerClosed:path attempts:80 completion:^{
          [self check:self.profileA.browserReady label:@"closing the manager preserves the embedded browser before Quit"];
          auto embedded=FindEmbeddedBrowser(path);
          if(!embedded) { [self check:NO label:@"embedded browser remains registered before application Quit"]; [self finish]; return; }
          EvaluateManager(embedded,@"document.title",^(id title,NSError *readError) {
            [self check:readError==nil && [title isEqual:@"Fixture"] label:@"application Quit is requested from a real CEF callback after manager close"];
            // This callback is still inside CefDoMessageLoopWork, itself entered
            // from the serial main queue. Direct terminateLater used to deadlock.
            self.applicationQuitFixture=YES;
            [NSApp terminate:nil];
            fprintf(stderr,"PASS application Quit returns out of its originating CEF callback before shutdown\n");
          });
        }];
      });
    }];
  }];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
  if(!self.applicationQuitFixture) return NSTerminateNow;
  if(self.terminationPending) return NSTerminateLater;
  self.terminationPending=YES;
  [NCChromiumRuntime shutdownWithCompletion:^(BOOL clean) {
    [self check:clean && !NCChromiumRuntime.isStarted && NCChromiumRuntime.liveBrowserCount==0 label:@"real AppKit terminateLater completes acknowledged CEF shutdown and replies"];
    fprintf(stderr,"ENGINE_SMOKE_%s\n",self.failures==0?"PASS":"FAIL");
    [sender replyToApplicationShouldTerminate:clean];
    if(!clean) { self.applicationQuitFixture=NO; [NSApp terminate:nil]; }
  }];
  return NSTerminateLater;
}
- (void)applicationWillTerminate:(NSNotification *)notification { [NCChromiumRuntime shutdown]; }
- (void)verifyExtensionIsolationAndToggle:(CefRefPtr<CefBrowser>)manager inspect:(NSString *)inspect {
  [self waitForBrowser:self.profileB attempts:80 completion:^{
    [self waitForBrowser:self.profilePrivate attempts:80 completion:^{
      [self.profileB evaluateJavaScript:@"document.documentElement.dataset.atlasExtensionFixture??null" completion:^(id second,NSError *secondError) {
        [self check:secondError==nil && (self.manualExtensionFixture ? second==NSNull.null : [second isEqual:@"active"]) label:self.manualExtensionFixture?@"native installation in profile A does not inject any script into profile B":@"the global test launch stages its own fixture copy in each normal profile"];
        [self.profilePrivate evaluateJavaScript:@"document.documentElement.dataset.atlasExtensionFixture??null" completion:^(id ephemeral,NSError *privateError) {
          [self check:privateError==nil && ephemeral==NSNull.null && ![self.profilePrivate openExtensionsManager] label:@"private pages do not run the default test extension or open management"];
          [self check:[NCChromiumRuntime openExtensionsWithProfileIdentifier:@"b2222222-2222-4222-8222-222222222222"] label:@"a separate profile opens its own native manager"];
          [self waitForNativeManager:self.profileB.profileCachePath attempts:80 completion:^(CefRefPtr<CefBrowser> other) {
            EvaluateManager(other,inspect,^(id result,NSError *error) {
              [self check:error==nil && [result isKindOfClass:NSDictionary.class] && ![result[@"devMode"] boolValue] && (self.manualExtensionFixture ? result[@"fixture"]==NSNull.null : [result[@"fixture"] isKindOfClass:NSString.class]) label:self.manualExtensionFixture?@"profile B's native extension list stays empty and developer mode remains unchanged":@"the separate profile has its own extension list and unchanged developer-mode preference"];
              [self checkFixtureExtensionEnabled:NO manager:manager completion:^{
                [self checkFixtureExtensionEnabled:YES manager:manager completion:^{
                  if(!self.manualExtensionFixture) {
                    EvaluateManager(manager,@"chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:false}).then(()=>true)",^(id reset,NSError *resetError) {
                      [self check:resetError==nil && [reset boolValue] label:@"the synthetic extension-manager preference is restored before disposable profile cleanup"];
                      [self finish];
                    });
                    return;
                  }
                  NSString *identifier=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:self.fixtureExtensionID options:NSJSONWritingFragmentsAllowed error:nil] encoding:NSUTF8StringEncoding];
                  NSString *remove=[NSString stringWithFormat:@"(async()=>{await chrome.management.uninstall(%@,{showConfirmDialog:false});await chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode:false});return !(await chrome.developerPrivate.getExtensionsInfo({includeDisabled:true,includeTerminated:true})).some(x=>x.id===%@)})()",identifier,identifier];
                  fprintf(stderr,"EXTENSION_REMOVE_CONFIRMATION_READY confirm only Atlas Synthetic Extension in the native dialog\n");
                  EvaluateManager(manager,remove,^(id removed,NSError *removeError) {
                    if(removeError) fprintf(stderr,"Synthetic extension removal diagnostic: %s\n",removeError.localizedDescription.UTF8String);
                    [self check:removeError==nil && [removed boolValue] label:@"the native engine removes only the generated fixture extension and restores the test preference"];
                    [self finish];
                  });
                }];
              }];
            });
          }];
        }];
      }];
    }];
  }];
}
- (void)checkFixtureExtensionEnabled:(BOOL)enabled manager:(CefRefPtr<CefBrowser>)manager completion:(void (^)(void))completion {
  NSString *identifier=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:self.fixtureExtensionID options:NSJSONWritingFragmentsAllowed error:nil] encoding:NSUTF8StringEncoding];
  NSString *script=[NSString stringWithFormat:@"chrome.management.setEnabled(%@,%@).then(()=>true)",identifier,enabled?@"true":@"false"];
  EvaluateManager(manager,script,^(id result,NSError *error) {
    [self check:error==nil && [result boolValue] label:enabled?@"native extension enable succeeds":@"native extension disable succeeds"];
    [self.profileA reload];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
      [self waitForBrowser:self.profileA attempts:80 completion:^{
        [self.profileA evaluateJavaScript:@"document.documentElement.dataset.atlasExtensionFixture==='active'" completion:^(id active,NSError *readError) {
          [self check:readError==nil && [active boolValue]==enabled label:enabled?@"enabling restores real content-script execution after reload":@"disabling prevents real content-script execution after reload"];
          // Manual installation already proved that B has no registered copy
          // and no injected script. Avoid introducing an unrelated hidden-view
          // reload into this local install/enable/remove acceptance sequence.
          if(enabled || self.manualExtensionFixture) { completion(); return; }
          [self.profileB reload];
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [self waitForBrowser:self.profileB attempts:80 completion:^{
              [self.profileB evaluateJavaScript:@"document.documentElement.dataset.atlasExtensionFixture==='active'" completion:^(id otherActive,NSError *otherError) {
                [self check:otherError==nil && [otherActive boolValue]!=self.manualExtensionFixture label:self.manualExtensionFixture?@"changing the extension in profile A leaves profile B unaffected after reload":@"disabling the fixture in profile A leaves profile B's independent copy enabled"];
                completion();
              }];
            }];
          });
        }];
      }];
    });
  });
}
- (void)waitForProfilePopup:(NSInteger)attempts completion:(void (^)(void))completion {
  if(self.profilePopup && self.profilePopup.browserReady && !self.profilePopup.isLoading && [self.profilePopup.pageURL hasSuffix:@"/popup"]) { completion(); return; }
  if(attempts==0) { [self check:NO label:@"opener-related popup is adopted as a separate Chromium view"]; [self finish]; return; }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
    [self waitForProfilePopup:attempts-1 completion:completion];
  });
}
- (void)closeProfileFixtures:(void (^)(void))completion {
  for(NCChromiumView *view in @[self.profileA,self.profileB,self.profilePrivate]) { [view close]; [view removeFromSuperview]; }
  if(self.profilePopup) { [self.profilePopup close]; [self.profilePopup removeFromSuperview]; }
  self.profileA=nil; self.profileB=nil; self.profilePrivate=nil; self.profilePopup=nil;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),dispatch_get_main_queue(),completion);
}
- (void)runProfilePopupSmoke:(void (^)(void))completion {
  NCChromiumView *parent=self.profileA;
  [parent removeFromSuperview]; [self.window.contentView addSubview:parent];
  [self.window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
  [parent layoutSubtreeIfNeeded]; [parent focusPage];
  NSString *script=@"(()=>{window.__popupReply=null;window.addEventListener('message',e=>{if(e.origin===location.origin&&e.data==='atlas-profile-fixture')window.__popupReply=e.data});const b=document.createElement('button');b.id='popup-fixture';b.textContent='Open fixture';b.style='position:absolute;left:10px;top:80px;width:140px;height:30px';b.onclick=()=>{window.__fixturePopup=window.open('about:blank','atlasProfileFixture');if(window.__fixturePopup)window.__fixturePopup.location.href='/popup'};document.body.append(b);const r=b.getBoundingClientRect();return {x:r.x+60,y:r.y+15}})()";
  [parent evaluateJavaScript:script completion:^(id value,NSError *error) {
    if(error || ![value isKindOfClass:NSDictionary.class]) { [self check:NO label:@"popup fixture button is ready"]; [self finish]; return; }
    NSPoint point=[parent convertPoint:NSMakePoint([value[@"x"] doubleValue],[value[@"y"] doubleValue]) toView:nil];
    for(NSNumber *type in @[@(NSEventTypeLeftMouseDown),@(NSEventTypeLeftMouseUp)]) {
      [NSApp sendEvent:[NSEvent mouseEventWithType:(NSEventType)type.integerValue location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
    }
    [self waitForProfilePopup:50 completion:^{
      NCChromiumView *popup=self.profilePopup;
      [popup evaluateJavaScript:@"(()=>{const result={hasOpener:!!window.opener,cookie:document.cookie,local:localStorage.getItem('profile_fixture')};window.opener.postMessage('atlas-profile-fixture',location.origin);return result})()" completion:^(id state,NSError *popupError) {
        [self check:popupError==nil && [state isKindOfClass:NSDictionary.class] && [state[@"hasOpener"] boolValue] && [state[@"cookie"] containsString:@"profile_fixture=A"] && [state[@"local"] isEqual:@"A"] && [popup.profileCachePath isEqual:parent.profileCachePath] label:@"named popup retains its real opener and only the originating profile storage"];
        [parent evaluateJavaScript:@"({reply:window.__popupReply,title:document.title,local:localStorage.getItem('profile_fixture')})" completion:^(id reply,NSError *parentError) {
          [self check:parentError==nil && [reply isKindOfClass:NSDictionary.class] && [reply[@"reply"] isEqual:@"atlas-profile-fixture"] && [reply[@"title"] isEqual:@"Fixture"] && [reply[@"local"] isEqual:@"A"] label:@"popup messaging leaves the parent Chromium view interactive and independent"];
          [popup executeJavaScript:@"window.close()"];
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [self check:self.profilePopupClosed && parent.browserReady label:@"a website can close its popup without closing its opener"];
            completion();
          });
        }];
      }];
    }];
  }];
}
- (void)runProfileStorageSmoke:(BOOL)reopening completion:(void (^)(void))completion {
  NSString *a=@"a1111111-1111-4111-8111-111111111111", *b=@"b2222222-2222-4222-8222-222222222222";
  self.profileA=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO profileIdentifier:a];
  self.profileB=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:NO profileIdentifier:b];
  self.profilePrivate=[[NCChromiumView alloc] initWithFrame:self.window.contentView.bounds privateBrowsing:YES profileIdentifier:a];
  for(NCChromiumView *view in @[self.profileA,self.profileB,self.profilePrivate]) {
    view.delegate=self; [view loadURL:[self.origin stringByAppendingString:@"/profile"]]; [self.window.contentView addSubview:view];
  }
  [self waitForBrowser:self.profileA attempts:80 completion:^{
    [self waitForBrowser:self.profileB attempts:80 completion:^{
      [self waitForBrowser:self.profilePrivate attempts:80 completion:^{
        [self check:[self.profileA.profileCachePath hasSuffix:[@"/AtlasProfile-" stringByAppendingString:a]] && [self.profileB.profileCachePath hasSuffix:[@"/AtlasProfile-" stringByAppendingString:b]] && ![self.profileA.profileCachePath isEqual:self.profileB.profileCachePath] && self.profilePrivate.profileCachePath.length==0 label:@"two persistent profiles have separate native caches and private storage has no cache path"];
        NSString *read=@"({cookie:document.cookie,local:localStorage.getItem('profile_fixture')})";
        void (^verify)(void)=^{
          [self.profileA evaluateJavaScript:read completion:^(id first,NSError *firstError) {
            [self.profileB evaluateJavaScript:read completion:^(id second,NSError *secondError) {
              [self.profilePrivate evaluateJavaScript:read completion:^(id ephemeral,NSError *privateError) {
                BOOL valid=firstError==nil && secondError==nil && privateError==nil && [first isKindOfClass:NSDictionary.class] && [second isKindOfClass:NSDictionary.class] && [ephemeral isKindOfClass:NSDictionary.class];
                if(reopening && valid) fprintf(stderr,"Synthetic persistence flags: A cookie=%d local=%d; B cookie=%d local=%d\n",[first[@"cookie"] containsString:@"profile_fixture=A"],[first[@"local"] isEqual:@"A"],[second[@"cookie"] containsString:@"profile_fixture=B"],[second[@"local"] isEqual:@"B"]);
                [self check:valid && [first[@"cookie"] containsString:@"profile_fixture=A"] && [first[@"local"] isEqual:@"A"] && [second[@"cookie"] containsString:@"profile_fixture=B"] && [second[@"local"] isEqual:@"B"] label:reopening ? @"profile-specific cookies and localStorage survive a real Chromium process restart" : @"cookies and localStorage stay isolated between persistent profiles"];
                [self check:valid && ![ephemeral[@"cookie"] containsString:@"profile_fixture="] && ephemeral[@"local"]==NSNull.null label:@"private context cannot read either persistent profile's website data"];
                if(reopening) { [self closeProfileFixtures:completion]; return; }
                [self runProfilePopupSmoke:^{ [self closeProfileFixtures:completion]; }];
              }];
            }];
          }];
        };
        if(reopening) { verify(); return; }
        [self.profileA evaluateJavaScript:@"document.cookie='profile_fixture=A; path=/; max-age=3600';localStorage.setItem('profile_fixture','A');true" completion:^(id ignored,NSError *firstError) {
          [self.profileB evaluateJavaScript:@"document.cookie='profile_fixture=B; path=/; max-age=3600';localStorage.setItem('profile_fixture','B');true" completion:^(id ignored,NSError *secondError) { verify(); }];
        }];
      }];
    }];
  }];
}
- (void)closeResourceBrowserAndWake:(NCChromiumView *)view {
  NSString *savedURL=view.pageURL;
  BOOL savedMuted=view.audioMuted;
  [view inspectResourceSafety:^(NSDictionary *snapshot,NSError *error) {
    [self check:error==nil && [snapshot[@"known"] boolValue] && ![snapshot[@"webAudio"] boolValue] && ![snapshot[@"unsavedForm"] boolValue] label:@"read-only page passes the final resource safety inspection"];
    [view requestResourceSleep:snapshot[@"token"] completion:^(BOOL closed) {
      [self check:closed && !view.browserReady && NCChromiumRuntime.liveBrowserCount==0 && self.window.visible label:@"resource sleep acknowledges actual Chromium destruction while preserving its window"];
      if(!closed) { [self finish]; return; }
      NSView *container=self.window.contentView;
      [view removeFromSuperview];
      self.stage=8;
      self.first=[[NCChromiumView alloc] initWithFrame:container.bounds];
      self.first.audioMuted=savedMuted;
      self.first.delegate=self;
      [self.first loadURL:savedURL];
      [container addSubview:self.first];
    }];
  }];
}
- (void)checkBeforeUnloadResourceGuard:(NCChromiumView *)view {
  [view evaluateJavaScript:@"(()=>{const b=document.createElement('button');b.id='resource-guard';b.textContent='Fixture action';b.style='position:absolute;left:10px;top:80px;width:140px;height:30px';document.body.append(b);window.__resourceUnload=e=>{e.preventDefault();e.returnValue=''};window.addEventListener('beforeunload',window.__resourceUnload);return true})()" completion:^(id ignored,NSError *error) {
    NSPoint point=[view convertPoint:NSMakePoint(70,95) toView:nil];
    for(NSNumber *type in @[@(NSEventTypeLeftMouseDown),@(NSEventTypeLeftMouseUp)]) {
      NSEvent *event=[NSEvent mouseEventWithType:(NSEventType)type.integerValue location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
      [NSApp sendEvent:event];
    }
    [view inspectResourceSafety:^(NSDictionary *snapshot,NSError *inspectError) {
      [view requestResourceSleep:snapshot[@"token"] completion:^(BOOL closed) {
        [self check:!closed && view.browserReady && NCChromiumRuntime.liveBrowserCount==1 label:@"native beforeunload denial keeps the existing Chromium browser alive without a forced close"];
        if(closed) { [self finish]; return; }
        [view evaluateJavaScript:@"window.removeEventListener('beforeunload',window.__resourceUnload);delete window.__resourceUnload;document.getElementById('resource-guard').remove();document.title" completion:^(id title,NSError *readError) {
          [self check:readError==nil && [title isEqual:@"First page"] label:@"a refused resource close leaves the same page interactive"];
          [self closeResourceBrowserAndWake:view];
        }];
      }];
    }];
  }];
}
- (void)checkResourceAudio:(NCChromiumView *)view {
  [view evaluateJavaScript:@"(()=>{window.__resourceAudio=new AudioContext();return true})()" completion:^(id ignored,NSError *error) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,200*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
      [view inspectResourceSafety:^(NSDictionary *snapshot,NSError *inspectError) {
        [self check:inspectError==nil && [snapshot[@"webAudio"] boolValue] label:@"native WebAudio inspection protects audio contexts without intercepting or muting their output"];
        [view evaluateJavaScript:@"(async()=>{await window.__resourceAudio.close();delete window.__resourceAudio;const c=document.createElement('canvas');c.width=2;c.height=2;c.id='resource-canvas';const v=document.createElement('video');v.id='resource-video';v.muted=true;v.srcObject=c.captureStream(30);document.body.append(c,v);window.__resourceVideoTick=setInterval(()=>c.getContext('2d').fillRect(0,0,2,2),33);await v.play();return true})()" completion:^(id ignored,NSError *videoError) {
          [view inspectResourceSafety:^(NSDictionary *media,NSError *mediaError) {
            if(videoError || mediaError) fprintf(stderr,"Synthetic video fixture: %s\n",(videoError ?: mediaError).localizedDescription.UTF8String);
            [self check:videoError==nil && mediaError==nil && [media[@"playingMedia"] boolValue] label:@"a real silent canvas video stream prevents resource sleep"];
            [view evaluateJavaScript:@"(()=>{clearInterval(window.__resourceVideoTick);delete window.__resourceVideoTick;const v=document.getElementById('resource-video');v.srcObject.getTracks().forEach(t=>t.stop());v.remove();document.getElementById('resource-canvas').remove();return true})()" completion:^(id ignored,NSError *cleanupError) {
              [self checkBeforeUnloadResourceGuard:view];
            }];
          }];
        }];
      }];
    });
  }];
}
- (void)runResourceSmoke:(NCChromiumView *)view {
  // Creation is asynchronous: closing and releasing the NSView immediately
  // must not leave an ownerless browser running after OnAfterCreated.
  NCChromiumView *pending=[[NCChromiumView alloc] initWithFrame:NSMakeRect(0,0,1,1)];
  [pending loadURL:[self.origin stringByAppendingString:@"/pending"]];
  [self.window.contentView addSubview:pending];
  [pending close]; [pending removeFromSuperview]; pending=nil;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
    [self check:NCChromiumRuntime.liveBrowserCount==1 label:@"closing during pending browser creation does not leak a Chromium browser"];
    [view inspectResourceSafety:^(NSDictionary *clean,NSError *error) {
      [self check:error==nil && [clean[@"known"] boolValue] && ![clean[@"unsavedForm"] boolValue] label:@"resource inspection recognizes an idle read-only document"];
      NSString *earlierToken=clean[@"token"];
      [view evaluateJavaScript:@"(()=>{const t=document.createElement('textarea');t.id='resource-draft';t.value='Synthetic unsaved draft';document.body.append(t);return true})()" completion:^(id ignored,NSError *setupError) {
        [view inspectResourceSafety:^(NSDictionary *dirty,NSError *inspectError) {
          [self check:inspectError==nil && [dirty[@"unsavedForm"] boolValue] && dirty[@"text"]==nil && dirty[@"value"]==nil label:@"unsaved form protection returns booleans without exposing its text"];
          [view requestResourceSleep:earlierToken completion:^(BOOL closed) {
            [self check:!closed && view.browserReady label:@"the native close rechecks and rejects a newly edited form"];
            [view evaluateJavaScript:@"document.getElementById('resource-draft').remove();true" completion:^(id ignored,NSError *cleanupError) {
              [self checkResourceAudio:view];
            }];
          }];
        }];
      }];
    }];
  });
}
- (void)waitForContextMenuInView:(NCChromiumView *)view attempts:(NSInteger)attempts completion:(void (^)(void))completion {
  [view evaluateJavaScript:@"typeof window.__ctosSpellSmoke==='object' && window.__ctosSpellSmoke!==null" completion:^(id value,NSError *error) {
    if(error==nil && [value respondsToSelector:@selector(boolValue)] && [value boolValue]) { completion(); return; }
    if(attempts==0) { [self check:NO label:@"native context-menu callback arrives before the fixture deadline"]; completion(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
      [self waitForContextMenuInView:view attempts:attempts-1 completion:completion];
    });
  }];
}
- (void)contextMenuFor:(NSString *)element view:(NCChromiumView *)view completion:(void (^)(void))completion {
  // These names and coordinates belong exclusively to generated smoke fields.
  [self.window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  [view layoutSubtreeIfNeeded];
  [view focusPage];
  NSString *script=[NSString stringWithFormat:@"(()=>{delete window.__ctosSpellSmoke;const el=document.getElementById('%@');el.focus();el.setSelectionRange(6,11);const r=el.getBoundingClientRect();return {x:r.x+82,y:r.y+12}})()",element];
  [view evaluateJavaScript:script completion:^(id value,NSError *error) {
    [self check:error==nil && [value isKindOfClass:NSDictionary.class] label:@"context-menu fixture is ready"];
    if(error || ![value isKindOfClass:NSDictionary.class]) { completion(); return; }
    NSPoint point=[view convertPoint:NSMakePoint([value[@"x"] doubleValue],[value[@"y"] doubleValue]) toView:nil];
    for (NSNumber *type in @[@(NSEventTypeRightMouseDown),@(NSEventTypeRightMouseUp)]) {
      NSEvent *event=[NSEvent mouseEventWithType:(NSEventType)type.integerValue location:point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
      [NSApp sendEvent:event];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,400*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
      [self waitForContextMenuInView:view attempts:10 completion:completion];
    });
  }];
}
- (void)runSensitiveSmoke:(NCChromiumView *)view {
  NSInteger previous=self.assistanceCount;
  self.expectingSensitiveDenial=YES;
  [self contextMenuFor:@"password" view:view completion:^{
    [view evaluateJavaScript:@"(()=>{const s=window[Symbol.for('nativechrome.editing.selection')];return {text:s?.text,sensitive:s?.sensitive}})()" completion:^(id value,NSError *error) {
      [self check:error==nil && self.assistanceCount==previous && self.sensitiveDenials==1 && [value[@"sensitive"] boolValue] && [value[@"text"] isEqual:@""] label:@"password context does not capture or dispatch text to writing assistance"];
      [self contextMenuFor:@"otp" view:view completion:^{
        [view replaceSelection:@"must never enter a credential field"];
        [view evaluateJavaScript:@"({password:document.getElementById('password').value,otp:document.getElementById('otp').value,capture:window[Symbol.for('nativechrome.editing.selection')]?.text})" completion:^(id values,NSError *readError) {
          [self check:readError==nil && self.assistanceCount==previous && self.sensitiveDenials==2 && [values[@"password"] isEqual:@"Hello synthetic credential"] && [values[@"otp"] isEqual:@"Hello 123456"] && [values[@"capture"] isEqual:@""] label:@"one-time-code fields reject assistance and replacement"];
          self.expectingSensitiveDenial=NO;
          unsetenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND");
          self.stage=5; self.sawNetworkLoading=NO;
          [view loadURL:@"http://example.com"];
        }];
      }];
    }];
  }];
}
- (void)checkPrivateSpelling:(void (^)(void))completion {
  setenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND","spell",1);
  [self.second evaluateJavaScript:@"(()=>{document.body.insertAdjacentHTML('beforeend','<textarea id=draft spellcheck=true style=\"position:absolute;left:10px;top:10px;width:270px;height:40px;font:16px monospace\">Hello wrold</textarea>');return true})()" completion:^(id ignored,NSError *error) {
    [self contextMenuFor:@"draft" view:self.second completion:^{
      [self.second evaluateJavaScript:@"window.__ctosSpellSmoke" completion:^(id state,NSError *stateError) {
        [self check:stateError==nil && [state isKindOfClass:NSDictionary.class] && self.second.privateBrowsing && [state[@"basicEnabled"] boolValue] && ![state[@"cloudEnabled"] boolValue] && [state[@"hasSpellingAction"] boolValue] label:@"private Chromium contexts also enable local spelling and disable the online service"];
        unsetenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND");
        completion();
      }];
    }];
  }];
}
- (void)runWritingSmoke:(NCChromiumView *)view {
  NSString *setup=@"(()=>{document.body.insertAdjacentHTML('beforeend','<textarea id=draft spellcheck=true style=\"position:absolute;left:10px;top:140px;width:440px;height:40px;font:16px monospace\"></textarea><textarea id=other style=\"position:absolute;left:10px;top:200px\">Other</textarea><input id=password type=password value=\"Hello synthetic credential\" style=\"position:absolute;left:10px;top:270px;font:16px monospace\"><input id=otp autocomplete=one-time-code value=\"Hello 123456\" style=\"position:absolute;left:10px;top:320px;font:16px monospace\">');const d=document.getElementById('draft');d.focus();document.execCommand('insertText',false,'Hello wrold');return true})()";
  [view evaluateJavaScript:setup completion:^(id result,NSError *error) {
    setenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND","spell",1);
    [view focusPage];
    [view evaluateJavaScript:@"document.getElementById('draft').select();true" completion:^(id ignored,NSError *selectionError) {
      // Real AppKit key events, including a word boundary, allow Chromium to
      // perform its normal spell-check path rather than only assigning a value.
      for (NSString *character in @[@"H",@"e",@"l",@"l",@"o",@" ",@"w",@"r",@"o",@"l",@"d",@" "]) {
        NSEvent *event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:self.window.windowNumber context:nil characters:character charactersIgnoringModifiers:character isARepeat:NO keyCode:0];
        [NSApp sendEvent:event];
      }
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,1500*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
      NSInteger previous=self.assistanceCount;
      [self contextMenuFor:@"draft" view:view completion:^{
        [view evaluateJavaScript:@"window.__ctosSpellSmoke" completion:^(id state,NSError *stateError) {
          fprintf(stderr,"Native spelling capabilities: %s\n",[[state description] UTF8String]);
          BOOL hasState=[state isKindOfClass:NSDictionary.class];
          [self check:stateError==nil && hasState && [state[@"hasSpellingAction"] boolValue] && [state[@"basicEnabled"] boolValue] && ![state[@"cloudEnabled"] boolValue] label:@"Chromium local spelling is configured with the online service disabled"];
          // On macOS the CEF spellEnabled parameter can remain false while
          // the actual native menu contains valid dictionary suggestions.
          [self check:hasState && [state[@"hasNativeSuggestions"] boolValue] && [state[@"misspelledWordPresent"] boolValue] label:@"macOS dictionary supplies native misspelling suggestions after normal typing"];
          [self check:self.assistanceCount==previous+1 && [self.lastAssistanceKind isEqual:@"spell"] && [self.lastAssistanceText isEqual:@"wrold"] && self.lastAssistanceEditable label:@"Fix spelling dispatches the captured selection with kind spell"];
          [view evaluateJavaScript:@"(()=>{const o=document.getElementById('other');o.focus();o.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true}));return true})()" completion:^(id ignored,NSError *focusError) {
            [view replaceSelection:@"Atlas's \"native\"\nwriting"];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
              [view evaluateJavaScript:@"({draft:document.getElementById('draft').value,other:document.getElementById('other').value})" completion:^(id values,NSError *insertError) {
                [self check:insertError==nil && [values[@"draft"] isEqual:@"Hello Atlas's \"native\"\nwriting "] && [values[@"other"] isEqual:@"Other"] label:@"spelling replacement uses the approved editor range after later focus and context changes"];
                setenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND","rewrite",1);
                [self contextMenuFor:@"draft" view:view completion:^{
                  [self check:[self.lastAssistanceKind isEqual:@"rewrite"] label:@"Improve writing remains a separate action"];
                  [view evaluateJavaScript:@"document.getElementById('draft').value='Changed after request';true" completion:^(id ignored,NSError *changeError) {
                    [view replaceSelection:@"stale result"];
                    [view evaluateJavaScript:@"document.getElementById('draft').value" completion:^(id text,NSError *readError) {
                      [self check:readError==nil && [text isEqual:@"Changed after request"] label:@"a stale AI result cannot overwrite subsequently edited text"];
                      setenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND","spell",1);
                      [self runSensitiveSmoke:view];
                    }];
                  }];
                }];
              }];
            });
          }];
        }];
      }];
    });
  }];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
  self.manualExtensionFixture=[NSProcessInfo.processInfo.arguments containsObject:@"--extension-picker-fixture"];
  for (NSString *argument in NSProcessInfo.processInfo.arguments) {
    if ([argument hasPrefix:@"--test-origin="]) self.origin = [argument substringFromIndex:14];
  }
  self.keepFixtureProfile=[NSProcessInfo.processInfo.arguments containsObject:@"--keep-profile-fixture"];
  self.reopenProfileFixture=[NSProcessInfo.processInfo.arguments containsObject:@"--reopen-profile-fixture"];
  self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100,100,800,550) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
  self.window.releasedWhenClosed = NO;
  NSView *container = [[NSView alloc] initWithFrame:NSMakeRect(0,0,800,550)];
  self.window.contentView = container;
  if([NSProcessInfo.processInfo.arguments containsObject:@"--application-quit-fixture"]) {
    self.stage=99; [self.window makeKeyAndOrderFront:nil]; [self runApplicationQuitSmoke]; return;
  }
  if([NSProcessInfo.processInfo.arguments containsObject:@"--extensions-native-probe"]) {
    self.stage=99; [self.window makeKeyAndOrderFront:nil]; [self runNativeExtensionsProbe]; return;
  }
  if([NSProcessInfo.processInfo.arguments containsObject:@"--extensions-only"]) {
    self.stage=99;
    [self.window makeKeyAndOrderFront:nil];
    [self runExtensionsSmoke];
    return;
  }
  if(self.reopenProfileFixture || [NSProcessInfo.processInfo.arguments containsObject:@"--profile-only"]) {
    self.stage=99;
    [self.window makeKeyAndOrderFront:nil];
    [self runProfileStorageSmoke:self.reopenProfileFixture completion:^{ [self finish]; }];
    return;
  }
  self.first = [[NCChromiumView alloc] initWithFrame:container.bounds];
  self.first.audioMuted = YES;
  self.first.delegate = self;
  [self.first loadURL:[self.origin stringByAppendingString:@"/first"]];
  [container addSubview:self.first];
  self.second = [[NCChromiumView alloc] initWithFrame:NSMakeRect(500,0,300,200) privateBrowsing:YES];
  self.second.delegate = self;
  [self.second loadURL:[self.origin stringByAppendingString:@"/private"]];
  [container addSubview:self.second];
  [self.window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [self check:NO label:@"engine integration completed before timeout"];
    [self finish];
  });
}
- (void)chromiumViewDidUpdateState:(NCChromiumView *)view {
  if ((self.stage == 5 || self.stage == 6) && view == self.first && view.isLoading) self.sawNetworkLoading = YES;
  if (view.isLoading || !view.browserReady) return;
  if (self.stage == 0 && [self.first.pageTitle isEqual:@"First page"] && [self.second.pageTitle isEqual:@"Private page"]) {
    self.stage = 1;
    [self check:self.first.browserReady && self.second.browserReady label:@"two independent Chromium views initialized"];
    [self check:[self.first.siteSecurityInfo[@"status"] isEqual:@"insecure"] && ![self.first.siteSecurityInfo[@"certificateValid"] boolValue] label:@"site security reports loaded HTTP as insecure without inventing a certificate"];
    [self check:self.first.audioMuted && !self.second.audioMuted label:@"mute set before asynchronous creation applies only to its Chromium browser"];
    self.first.audioMuted=NO;
    [self check:!self.first.audioMuted && !self.second.audioMuted label:@"native Chromium playback can be unmuted without changing another tab"];
    self.first.audioMuted=YES;
    [self.first getPageText:^(NSString *text) {
      [self check:[text containsString:@"Native Chromium engine"] label:@"page-context extraction"];
      [self.first evaluateJavaScript:@"({answer:window.smokeAnswer,engine:navigator.userAgent})" completion:^(id value,NSError *error) {
        [self check:error == nil && [value[@"answer"] isEqual:@42] && [value[@"engine"] containsString:@"Chrome/156"] label:@"Chromium JavaScript evaluation"];
        [self.first evaluateJavaScript:@"document.cookie='native_smoke=normal; path=/';document.cookie" completion:^(id normalCookies, NSError *normalError) {
          [self.second evaluateJavaScript:@"document.cookie" completion:^(id privateCookies, NSError *privateError) {
            [self check:normalError == nil && privateError == nil && [normalCookies containsString:@"native_smoke=normal"] && ![privateCookies containsString:@"native_smoke=normal"] label:@"private tab cannot read the normal session cookie"];
            [self.first getSiteCookieCount:^(NSInteger count,NSError *cookieError) { [self check:cookieError==nil && count>=1 label:@"page cookie count reads native normal storage without exposing cookie values"]; }];
            [self.second getSiteCookieCount:^(NSInteger count,NSError *cookieError) { [self check:cookieError==nil && count==0 label:@"an empty private cookie store completes with a real zero count"]; }];
            [self check:[self.first.profileCachePath hasSuffix:@"/Default"] label:@"legacy browsing keeps the original default Chromium cache"];
            [self runProfileStorageSmoke:NO completion:^{
            [self checkPrivateSpelling:^{
              self.stage = 2;
              [self.second close];
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                [self check:self.window.visible && self.first.browserReady && !self.second.browserReady label:@"closing one tab preserves the browser window and other tab"];
                [self.first loadURL:[self.origin stringByAppendingString:@"/next"]];
              });
            }];
            }];
          }];
        }];
      }];
    }];
  } else if (self.stage == 2 && view == self.first && [view.pageTitle isEqual:@"Next page"]) {
    self.stage = 3;
    [self check:view.canGoBack label:@"navigation history is available"];
    [view goBack];
  } else if (self.stage == 3 && view == self.first && [view.pageTitle isEqual:@"First page"]) {
    self.stage = 4;
    [self check:view.canGoForward label:@"back navigation restores the previous page"];
    [view evaluateJavaScript:@"document.title" completion:^(id value,NSError *error) {
      [self check:error == nil && [value isEqual:@"First page"] label:@"restored tab remains interactive"];
      [self runResourceSmoke:view];
    }];
  } else if (self.stage == 8 && view == self.first && [view.pageTitle isEqual:@"First page"]) {
    [self check:view.audioMuted label:@"muted playback is preserved after resource sleep recreates Chromium"];
    self.stage=4;
    [self check:view.browserReady && NCChromiumRuntime.liveBrowserCount==1 && !view.canGoBack label:@"waking recreates Chromium at the retained URL with a fresh navigation stack"];
    [self runWritingSmoke:view];
  } else if (self.stage == 5 && view == self.first && self.sawNetworkLoading && [view.pageTitle isEqual:@"Example Domain"]) {
    [self check:[view.pageURL containsString:@"example.com"] label:@"public HTTP web navigation"];
    self.stage = 6; self.sawNetworkLoading = NO;
    [view loadURL:@"https://example.com"];
  } else if (self.stage == 6 && view == self.first && self.sawNetworkLoading && [view.pageTitle isEqual:@"Example Domain"]) {
    self.stage = 7;
    [view getPageText:^(NSString *text) {
      [self check:[view.pageURL hasPrefix:@"https://example.com"] && text.length > 0 label:@"public HTTPS navigation and page extraction"];
      NSDictionary *security=view.siteSecurityInfo;
      [self check:[security[@"url"] hasPrefix:@"https://example.com"] && [security[@"status"] isEqual:@"secure"] && [security[@"certificateValid"] boolValue] && [security[@"subject"] length]>0 && [security[@"issuer"] length]>0 && [security[@"validFrom"] isKindOfClass:NSDate.class] && [security[@"validTo"] isKindOfClass:NSDate.class] label:@"site security comes from the live TLS certificate with subject, issuer and validity dates"];
      [self finish];
    }];
  }
}
- (void)chromiumView:(NCChromiumView *)view didFailLoad:(NSString *)message {
  if (self.expectingSensitiveDenial && [message containsString:@"sensitive"]) {
    self.sensitiveDenials++;
    return;
  }
  [self check:NO label:[@"load: " stringByAppendingString:message]];
}
- (void)chromiumView:(NCChromiumView *)view didCreatePopup:(NCChromiumView *)popup {
  if(view!=self.profileA) { [self check:NO label:@"popup belongs to the expected synthetic opener"]; [popup close]; return; }
  self.profilePopup=popup; self.profilePopupClosed=NO;
  popup.delegate=self; popup.frame=self.window.contentView.bounds;
  [self.window.contentView addSubview:popup];
}
- (void)chromiumViewDidClosePopup:(NCChromiumView *)popup {
  if(popup==self.profilePopup) { self.profilePopupClosed=YES; [popup removeFromSuperview]; }
}
- (void)chromiumView:(NCChromiumView *)view didRequestAssistance:(NSString *)text editable:(BOOL)editable {
  self.assistanceCount++;
  self.lastAssistanceKind=view.assistanceRequestKind;
  self.lastAssistanceText=text;
  self.lastAssistanceEditable=editable;
}
@end
int main(int argc, char *argv[]) {
  @autoreleasepool {
    NSString *temporaryProfile = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"NativeChrome-EngineSmoke-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    for(NSString *argument in NSProcessInfo.processInfo.arguments) if([argument hasPrefix:@"--test-profile-directory="]) {
      NSString *candidate=[argument substringFromIndex:[@"--test-profile-directory=" length]].stringByResolvingSymlinksInPath;
      NSString *temporaryRoot=NSTemporaryDirectory().stringByResolvingSymlinksInPath;
      if(![candidate hasPrefix:[temporaryRoot stringByAppendingString:@"/"]] || ![candidate containsString:@"/native-chrome-engine-smoke."] || ![candidate.lastPathComponent isEqual:@"Profile"]) {
        fprintf(stderr,"ENGINE_SMOKE_FAIL invalid synthetic profile directory\n"); return 2;
      }
      temporaryProfile=candidate;
    }
    setenv("NATIVE_CHROME_USER_DATA_DIR", temporaryProfile.UTF8String, 1);
    setenv("NATIVE_CHROME_TESTING", "1", 1);
    for(NSString *argument in NSProcessInfo.processInfo.arguments) if([argument hasPrefix:@"--test-pid-path="]) {
      NSString *pidPath=[argument substringFromIndex:[@"--test-pid-path=" length]].stringByResolvingSymlinksInPath;
      if([pidPath.stringByDeletingLastPathComponent isEqual:temporaryProfile.stringByDeletingLastPathComponent] && [pidPath.lastPathComponent hasPrefix:@"process-"]) {
        [[NSString stringWithFormat:@"%d",getpid()] writeToFile:pidPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
      }
    }
    [NCApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    EngineSmoke *delegate = [EngineSmoke new];
    NSApp.delegate = delegate;
    [NSApp run];
    if(!delegate.keepFixtureProfile) [[NSFileManager defaultManager] removeItemAtPath:temporaryProfile error:nil];
  }
}
