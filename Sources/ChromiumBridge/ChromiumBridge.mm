#import "ChromiumBridge.h"
#import <objc/runtime.h>
#ifdef ATLAS_CHROMIUM_HOST
#import "../ChromiumIsolation/HostView.h"
#include "include/cef_render_handler.h"
#include "atlas_shields.h"
#include <string_view>
#endif

#include <algorithm>
#include <atomic>
#include <map>
#include <set>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <memory>
#include <string>
#include <vector>
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_command_ids.h"
#include "include/cef_context_menu_handler.h"
#include "include/cef_cookie.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_download_handler.h"
#include "include/cef_jsdialog_handler.h"
#include "include/cef_parser.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_ssl_status.h"
#include "include/cef_string_visitor.h"
#include "include/cef_version.h"
#include "include/cef_task.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

namespace {
#if defined(ATLAS_CIRCUIT_PROBE)
#if !defined(ATLAS_CHROMIUM_HOST) || !defined(ATLAS_ISOLATION_TEST)
#error Circuit probes must use the disposable Chromium XPC host
#endif
// Set only from the test host's signed Info.plist, before CefInitialize.
int gCircuitPort = 0;
#endif
bool gStarted = false;
uint16_t gMeshPort = 0;
bool gShuttingDown = false;
int gBrowserCount = 0;
int gPendingBrowserCount = 0;
int gMessagePumpDepth = 0;
std::atomic<uint64_t> gPumpGeneration{0};
std::mutex gPumpMutex;
int64_t gNextPumpTime = 0;
std::unique_ptr<CefScopedLibraryLoader> gLoader;
NSTimer *gFallbackTimer = nil;
NSHashTable<NCChromiumView *> *gViews = nil;
NSString *gRootCachePath = nil;
NSMutableDictionary<NSString *, NCChromiumView *> *gPendingPopupViews = nil;
std::map<std::string, CefRefPtr<CefRequestContext>> gProfileContexts;
std::map<int, CefRefPtr<CefBrowser>> gAuxiliaryBrowsers;
std::map<std::string, int> gExtensionManagerProfiles;
std::set<std::string> gPendingExtensionManagerProfiles;
std::set<int> gWebsiteAuthenticationSources;

void PumpChromiumWork() {
  struct PumpScope {
    PumpScope() { ++gMessagePumpDepth; }
    ~PumpScope() { --gMessagePumpDepth; }
  } scope;
  CefDoMessageLoopWork();
}

NSString *NS(const CefString& value) {
  auto utf8 = value.ToString();
  return [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding] ?: @"";
}
CefString CS(NSString *value) { return CefString([value UTF8String] ?: ""); }

#ifdef ATLAS_CHROMIUM_HOST
#include "AtlasShields.inc"
#endif
NSError *EngineError(NSString *message) {
  return [NSError errorWithDomain:@"NativeChrome.Chromium" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
NSDate *CertificateDate(const CefBaseTime& value) {
  if (!value.val) return nil;
  CefTime converted;
  if (!cef_time_from_basetime(value, &converted)) return nil;
  return [NSDate dateWithTimeIntervalSince1970:converted.GetDoubleT()];
}
class SiteCookieCountVisitor : public CefCookieVisitor {
public:
  explicit SiteCookieCountVisitor(void (^completion)(NSInteger, NSError *)) : completion_([completion copy]) {}
  bool Visit(const CefCookie&, int, int total, bool&) override { count_ = total; return true; }
  void failed() { error_ = EngineError(@"Cookies for this page could not be read."); }
  ~SiteCookieCountVisitor() override {
    auto completion = completion_;
    NSInteger count = count_;
    NSError *error = error_;
    // CEF also releases the visitor when a successful visit finds zero cookies.
    dispatch_async(dispatch_get_main_queue(), ^{ completion(count, error); });
  }
private:
  NSInteger count_ = 0;
  NSError *error_ = nil;
  void (^completion_)(NSInteger, NSError *);
  IMPLEMENT_REFCOUNTING(SiteCookieCountVisitor);
};
constexpr int kAskSelectionCommand = MENU_ID_USER_FIRST + 101;
constexpr int kImproveWritingCommand = MENU_ID_USER_FIRST + 102;
constexpr int kFixSpellingCommand = MENU_ID_USER_FIRST + 103;
constexpr int kCopyImageCommand = MENU_ID_USER_FIRST + 110;
constexpr int kSaveImageCommand = MENU_ID_USER_FIRST + 111;
constexpr int kCopyImageAddressCommand = MENU_ID_USER_FIRST + 112;
constexpr int kOpenImageCommand = MENU_ID_USER_FIRST + 113;
bool IsEngineSmoke() {
#ifdef ATLAS_CHROMIUM_HOST
  return false;  // no environment-selected overrides in the service
#else
  return [NSProcessInfo.processInfo.environment[@"NATIVE_CHROME_TESTING"] isEqualToString:@"1"];
#endif
}
void ConfigureLocalSpelling(CefRefPtr<CefRequestContext> context) {
  if (!context) return;
  // Chromium uses NSSpellChecker on macOS. Enhanced/online spelling is never
  // needed for the platform dictionary or the explicit, local AI workflow.
  for (const auto& [name, enabled] : std::vector<std::pair<const char*, bool>>{
         {"browser.enable_spellchecking", true}, {"spellcheck.use_spelling_service", false}}) {
    auto value = CefValue::Create();
    value->SetBool(enabled);
    CefString error;
    if (!context->SetPreference(name, value, error))
      NSLog(@"Chromium could not configure its local spelling preference: %s", name);
  }
}
class LocalSpellingContext : public CefRequestContextHandler {
public:
#ifdef ATLAS_CHROMIUM_HOST
  // Includes requests from workers with no associated browser or frame.
  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
      bool, bool, const CefString& initiator, bool&) override {
    return FilterRequest(browser, frame, request, initiator);
  }
#endif
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
    ConfigureLocalSpelling(context);
  }
private:
  IMPLEMENT_REFCOUNTING(LocalSpellingContext);
};

// The legacy global context is untouched. New profile caches must remain under
// the same installation root, as required by CEF's sandbox and singleton lock.
CefRefPtr<CefRequestContext> ProfileContext(NSString *identifier, BOOL privateBrowsing, NSError **error) {
  if (privateBrowsing) {
    CefRequestContextSettings settings;
    return CefRequestContext::CreateContext(settings, new LocalSpellingContext());
  }
  if (!identifier.length) return CefRequestContext::GetGlobalContext();
  auto key = std::string(identifier.UTF8String);
  auto existing = gProfileContexts.find(key);
  if (existing != gProfileContexts.end()) return existing->second;
  NSFileManager *files = NSFileManager.defaultManager;
  // CEF's Chrome profile manager requires a direct child, not a nested path.
  NSString *path = [gRootCachePath stringByAppendingPathComponent:[@"AtlasProfile-" stringByAppendingString:identifier]];
  for (NSString *directory in @[path]) {
    NSDictionary *attributes = [files attributesOfItemAtPath:directory error:nil];
    if (attributes && ![attributes[NSFileType] isEqual:NSFileTypeDirectory]) {
      if (error) *error = EngineError(@"This profile's website storage is unavailable. Existing data has been preserved.");
      return nullptr;
    }
    if (!attributes && ![files createDirectoryAtPath:directory withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:error]) return nullptr;
    char canonical[PATH_MAX];
    if (!realpath(directory.fileSystemRepresentation, canonical) || ![[NSString stringWithUTF8String:canonical] isEqualToString:directory]) {
      if (error) *error = EngineError(@"This profile's website storage must remain in its own directory.");
      return nullptr;
    }
    if (![files setAttributes:@{NSFilePosixPermissions:@0700} ofItemAtPath:directory error:error]) return nullptr;
  }
  CefRequestContextSettings settings;
  CefString(&settings.cache_path) = CS(path);
  settings.persist_session_cookies = true;
  auto context = CefRequestContext::CreateContext(settings, new LocalSpellingContext());
  if (context) gProfileContexts.emplace(key, context);
  else if (error) *error = EngineError(@"Chromium could not initialize this profile's website storage.");
  return context;
}

void FocusAuxiliaryBrowser(CefRefPtr<CefBrowser> browser) {
  if (!browser) return;
  id native = (__bridge id)browser->GetHost()->GetWindowHandle();
  NSWindow *window = [native isKindOfClass:NSWindow.class] ? native : [native isKindOfClass:NSView.class] ? [(NSView *)native window] : nil;
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  browser->GetHost()->SetFocus(true);
}
void CloseAuxiliaryBrowsers() {
  auto browsers = gAuxiliaryBrowsers;
  for (const auto& [identifier, browser] : browsers) browser->GetHost()->CloseBrowser(true);
}
class ExtensionManagerClient : public CefClient, public CefLifeSpanHandler {
public:
  explicit ExtensionManagerClient(std::string profile) : profile_(std::move(profile)) {
    ++gPendingBrowserCount;
    gPendingExtensionManagerProfiles.insert(profile_);
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  void creationFailed() {
    if (awaitingCreation_) { --gPendingBrowserCount; awaitingCreation_ = false; }
    gPendingExtensionManagerProfiles.erase(profile_);
  }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    creationFailed();
    ++gBrowserCount;
    gAuxiliaryBrowsers[browser->GetIdentifier()] = browser;
    gExtensionManagerProfiles.try_emplace(profile_, browser->GetIdentifier());
    if (gShuttingDown) browser->GetHost()->CloseBrowser(true);
    else FocusAuxiliaryBrowser(browser);
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    const int identifier = browser->GetIdentifier();
    gAuxiliaryBrowsers.erase(identifier);
    auto profile = gExtensionManagerProfiles.find(profile_);
    if (profile != gExtensionManagerProfiles.end() && profile->second == identifier) gExtensionManagerProfiles.erase(profile);
    --gBrowserCount;
  }
private:
  std::string profile_;
  bool awaitingCreation_ = true;
  IMPLEMENT_REFCOUNTING(ExtensionManagerClient);
};

CefString SafeHttpsOrigin(const CefString& url) {
  CefURLParts parts;
  if (!CefParseURL(url, parts) || CefString(&parts.scheme) != "https" ||
      CefString(&parts.host).empty() || !CefString(&parts.username).empty() ||
      !CefString(&parts.password).empty()) {
    return {};
  }
  NSURLComponents *components = [NSURLComponents componentsWithString:NS(url)];
  if (!components || components.user || components.password) return {};
  return CefString(&parts.origin).ToString();
}

// Use Chrome's Views-backed dialog host for the website's own WebAuthn request.
// This window is scoped to one origin and uses the source browser's context.
class WebsiteAuthenticationClient : public CefClient,
                                    public CefLifeSpanHandler,
                                    public CefRequestHandler,
                                    public CefResourceRequestHandler,
                                    public CefCommandHandler,
                                    public CefContextMenuHandler,
                                    public CefDialogHandler,
                                    public CefDownloadHandler,
                                    public CefDragHandler,
                                    public CefPermissionHandler {
public:
  WebsiteAuthenticationClient(int source, CefString url, CefString origin, CefRefPtr<CefRequestContext> context)
      : source_(source), url_(std::move(url)), origin_(std::move(origin)), context_(std::move(context)) {
    ++gPendingBrowserCount;
    gWebsiteAuthenticationSources.insert(source_);
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefCommandHandler> GetCommandHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
  CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefDragHandler> GetDragHandler() override { return this; }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }

  void creationFailed() {
    if (finishPending()) gWebsiteAuthenticationSources.erase(source_);
  }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    finishPending();
    ++gBrowserCount;
    gAuxiliaryBrowsers[browser->GetIdentifier()] = browser;
    auto actualContext = browser->GetHost()->GetRequestContext();
    if (gShuttingDown || !actualContext || !context_->IsSame(actualContext)) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (browser->IsValid()) browser->GetHost()->CloseBrowser(true);
      });
      return;
    }
    const CefString url = url_;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (gShuttingDown || !browser->IsValid()) return;
      FocusAuxiliaryBrowser(browser);
      if (auto frame = browser->GetMainFrame()) frame->LoadURL(url);
    });
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    gAuxiliaryBrowsers.erase(browser->GetIdentifier());
    gWebsiteAuthenticationSources.erase(source_);
    --gBrowserCount;
  }
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&,
                     const CefString&, WindowOpenDisposition, bool, const CefPopupFeatures&,
                     CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                     CefRefPtr<CefDictionaryValue>&, bool*) override {
    return true;
  }
  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                      bool, bool) override {
    if (!frame || !request) return true;
    const auto url = request->GetURL();
    const auto origin = SafeHttpsOrigin(url);
    if (frame->IsMain()) return origin != origin_;
    return origin.empty() && url != "about:blank" && url != "about:srcdoc";
  }
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString& url,
                        WindowOpenDisposition disposition, bool) override {
    return disposition != CEF_WOD_CURRENT_TAB || SafeHttpsOrigin(url) != origin_;
  }
  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
      bool, bool, const CefString& initiator, bool&) override {
#ifdef ATLAS_CHROMIUM_HOST
    if (auto handler = FilterRequest(browser, frame, request, initiator)) return handler;
#endif
    return this;
  }
  void OnProtocolExecution(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                           CefRefPtr<CefRequest>, bool& allowOSExecution) override {
    allowOSExecution = false;
  }
  bool OnCertificateError(CefRefPtr<CefBrowser>, cef_errorcode_t, const CefString&,
                          CefRefPtr<CefSSLInfo>, CefRefPtr<CefCallback> callback) override {
    callback->Cancel();
    return true;
  }
  bool OnSelectClientCertificate(CefRefPtr<CefBrowser>, bool, const CefString&, int,
                                 const X509CertificateList&, CefRefPtr<CefSelectClientCertificateCallback> callback) override {
    callback->Select(nullptr);
    return true;
  }
  bool OnChromeCommand(CefRefPtr<CefBrowser>, int command, cef_window_open_disposition_t) override {
    switch (command) {
      case IDC_CLOSE_WINDOW:
      case IDC_CLOSE_TAB:
      case IDC_RELOAD:
      case IDC_CUT:
      case IDC_COPY:
      case IDC_PASTE:
        return false;
      default:
        return true;
    }
  }
  bool IsChromeAppMenuItemVisible(CefRefPtr<CefBrowser>, int) override { return false; }
  bool IsChromeToolbarButtonVisible(cef_chrome_toolbar_button_type_t) override { return false; }
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                           CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel> model) override {
    model->Clear();
  }
  bool OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode, const CefString&, const CefString&,
                    const std::vector<CefString>&, const std::vector<CefString>&, const std::vector<CefString>&,
                    CefRefPtr<CefFileDialogCallback> callback) override {
    callback->Cancel();
    return true;
  }
  bool CanDownload(CefRefPtr<CefBrowser>, const CefString&, const CefString&) override { return false; }
  bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem>, const CefString&,
                        CefRefPtr<CefBeforeDownloadCallback>) override { return true; }
  bool OnDragEnter(CefRefPtr<CefBrowser>, CefRefPtr<CefDragData>, DragOperationsMask) override { return true; }
  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&, uint32_t,
                                      CefRefPtr<CefMediaAccessCallback> callback) override {
    callback->Cancel();
    return true;
  }
  bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, const CefString&, uint32_t,
                              CefRefPtr<CefPermissionPromptCallback> callback) override {
    // Dismiss without persisting a deny into the source profile's site settings.
    callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
    return true;
  }
private:
  bool finishPending() {
    if (!awaitingCreation_) return false;
    awaitingCreation_ = false;
    --gPendingBrowserCount;
    return true;
  }
  const int source_;
  const CefString url_;
  const CefString origin_;
  const CefRefPtr<CefRequestContext> context_;
  bool awaitingCreation_ = true;
  IMPLEMENT_REFCOUNTING(WebsiteAuthenticationClient);
};

class ProfileStoreFlush : public CefCompletionCallback {
public:
  explicit ProfileStoreFlush(std::shared_ptr<std::atomic<size_t>> pending) : pending_(pending) {}
  void OnComplete() override { --*pending_; }
private:
  std::shared_ptr<std::atomic<size_t>> pending_;
  IMPLEMENT_REFCOUNTING(ProfileStoreFlush);
};
struct ProfileFlushState {
  std::shared_ptr<std::atomic<size_t>> pending;
  size_t contexts = 0, unavailable = 0;
};
ProfileFlushState BeginPersistentProfileCookieFlush() {
  std::vector<CefRefPtr<CefRequestContext>> contexts{CefRequestContext::GetGlobalContext()};
  for (const auto& [identifier, context] : gProfileContexts) contexts.push_back(context);
  auto pending = std::make_shared<std::atomic<size_t>>(contexts.size());
  ProfileFlushState result{pending,contexts.size(),0};
  for (const auto& context : contexts) {
    auto cookies = context->GetCookieManager(nullptr);
    if (!cookies || !cookies->FlushStore(new ProfileStoreFlush(pending))) { --*pending; ++result.unavailable; }
  }
  return result;
}
void FlushPersistentProfileCookies() {
  auto result = BeginPersistentProfileCookieFlush();
  const auto& pending = result.pending;
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
  while (pending->load() && deadline.timeIntervalSinceNow > 0) {
    @autoreleasepool {
      PumpChromiumWork();
      [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
  }
  if (pending->load()) NSLog(@"Chromium profile storage flush did not finish before shutdown.");
  if (IsEngineSmoke()) fprintf(stderr,"Synthetic cookie flush: contexts=%zu unavailable=%zu pending=%zu\n",result.contexts,result.unavailable,pending->load());
}

const char kTrackUserEditingScript[] = R"JS(
(() => {
  const installed=Symbol.for('ctos.resources.editingListener');
  const dirty=Symbol.for('ctos.resources.userEdited');
  if(window[installed]) return;
  window[installed]=true;
  // Composed input events also reach the document from closed shadow roots.
  // Keep this sticky until navigation: the browser cannot verify an app's save.
  for(const name of ['beforeinput','input','change']) document.addEventListener(name,event=>{
    if(event.isTrusted) window[dirty]=true;
  },true);
})()
)JS";

// Used only in a DevTools isolated world. A site cannot replace our DOM
// methods or input accessors. No field contents are returned to the host.
const char kVisualSafetyScript[] = R"JS(
(() => {
  if (window !== top || document.visibilityState !== 'visible' ||
      !/^https?:$/.test(location.protocol) || document.readyState !== 'complete') return false;
  const sensitive = /password|passcode|passphrase|secret|token|verification|one[-_ ]?time|otp|\bpin\b|cc-|card|cvv|cvc|iban|routing|account|ssn|username|email|phone|address|postal|bday|birth/i;
  let budget = 50000;
  function safe(root) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
    for (let el; (el = walker.nextNode());) {
      if (--budget < 0) return false;
      const tag = el.localName;
      if (el.shadowRoot && !safe(el.shadowRoot)) return false;
      if (['iframe','frame','object','embed','fencedframe'].includes(tag)) {
        if (el.getClientRects().length) return false;
      }
      if (el.isContentEditable && (el.textContent.length || el === document.activeElement)) return false;
      if (!['input','select','textarea'].includes(tag)) continue;
      const type = el.type;
      if (['hidden','submit','image','reset','button'].includes(type)) continue;
      if (['password','email','tel','file'].includes(type) ||
          ['id','name','autocomplete','aria-label','placeholder'].some(attr => sensitive.test(el.getAttribute(attr) || ''))) return false;
      if (tag === 'select') {
        if ([...el.options].some(o => o.selected !== o.defaultSelected)) return false;
      } else if (['checkbox','radio'].includes(type)) {
        if (el.checked !== el.defaultChecked) return false;
      } else if (!['color','range'].includes(type) && el.value.length) return false;
    }
    return true;
  }
  return safe(document);
})()
)JS";

// Only boolean activity leaves the renderer. Opaque frames and custom editors
// are protected rather than assumed safe. No form value or page text is sent.
const char kResourceSafetyScript[] = R"JS(
(() => {
  const result={known:true,playingMedia:false,unsavedForm:false,editable:false,url:location.href};
  let budget=20000, frames=0;
  const scan=(root) => {
    const doc=root.ownerDocument||root;
    const walker=doc.createTreeWalker(root,1);
    let el;
    while((el=walker.nextNode())) {
      if(--budget<0) { result.known=false; return; }
      const tag=el.localName;
      if(el.shadowRoot) scan(el.shadowRoot);
      else if(tag?.includes('-')) result.known=false;
      if(tag==='object'||tag==='embed') result.known=false;
      if(tag==='audio'||tag==='video') {
        if(!el.paused&&!el.ended || el.srcObject?.active) result.playingMedia=true;
      }
      if(el.isContentEditable) result.editable=true;
      if(el.disabled||el.readOnly) continue;
      if(tag==='input') {
        if(el.type==='checkbox'||el.type==='radio') { if(el.checked!==el.defaultChecked) result.unsavedForm=true; }
        else if(el.type==='file') { if(el.files?.length) result.unsavedForm=true; }
        else if(!['hidden','button','submit','reset','image'].includes(el.type)) {
          if(el.value!==el.defaultValue || el.value.length) result.unsavedForm=true;
        }
      } else if(tag==='textarea') {
        if(el.value!==el.defaultValue || el.value.length) result.unsavedForm=true;
      } else if(tag==='select') {
        if([...el.options].some(o=>o.selected!==o.defaultSelected)) result.unsavedForm=true;
      }
      if(tag==='iframe'||tag==='frame') {
        try { if(++frames>64 || !el.contentDocument) result.known=false; else inspect(el.contentDocument); }
        catch { result.known=false; }
      }
      if(!result.known || result.playingMedia || result.unsavedForm || result.editable) return;
    }
  };
  const inspect=(doc) => {
    if(doc.readyState!=='complete') result.known=false;
    if(doc.defaultView?.[Symbol.for('ctos.resources.userEdited')]) result.unsavedForm=true;
    if(typeof doc.defaultView?.onbeforeunload==='function') result.unsavedForm=true;
    const active=doc.activeElement;
    if(active?.isContentEditable || active?.matches?.('input:not([type=hidden]):not([type=button]):not([type=submit]),textarea,select')) result.editable=true;
    scan(doc);
  };
  inspect(document);
  return result;
})()
)JS";

// Captured in the page's own frame, before the native context menu steals focus.
const char kCaptureEditorScript[] = R"JS(
(() => {
  const key=Symbol.for('nativechrome.editing.selection');
  const sensitiveField=(el) => {
    const tokens=(el?.getAttribute?.('autocomplete')||'').toLowerCase().split(/\s+/);
    return !!el?.matches?.('input[type=password],input[type=hidden]') || tokens.some(t =>
      ['current-password','new-password','one-time-code'].includes(t) || t.startsWith('cc-'));
  };
  const capture=(event) => {
    const target=event?.target instanceof Element ? event.target.closest('input,textarea,[contenteditable]') : null;
    let el=target || document.activeElement;
    const selected=window.getSelection();
    let range=selected?.rangeCount ? selected.getRangeAt(0).cloneRange() : null;
    if(!el?.matches?.('input,textarea,[contenteditable]')) {
      const parent=range?.commonAncestorContainer?.nodeType===1 ? range.commonAncestorContainer : range?.commonAncestorContainer?.parentElement;
      el=parent?.closest?.('[contenteditable]') || el;
    }
    const sensitive=sensitiveField(el);
    const input=el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement;
    const editable=!sensitive && !el?.disabled && !el?.readOnly && !!(input || el?.isContentEditable);
    let start=input ? (el.selectionStart??0) : 0;
    let end=input ? (el.selectionEnd??0) : 0;
    if(input && start===end) { start=0; end=el.value.length; }
    if(editable && !input && (!range || range.collapsed)) {
      range=document.createRange(); range.selectNodeContents(el);
    }
    const text=sensitive ? '' : input ? el.value.slice(start,end) : range?.toString() || (editable ? el.innerText : '');
    window[key]={el,range,start,end,text,editable,sensitive,
      valid:()=>!!el?.isConnected && !sensitiveField(el)};
  };
  const installed=Symbol.for('nativechrome.editing.listener');
  if(!window[installed]) { document.addEventListener('contextmenu',capture,true); window[installed]=true; }
  capture(null);
})()
)JS";
const char kReplaceEditorFunction[] = R"JS(
( (replacement,requestId) => {
  const key=Symbol.for('nativechrome.editing.assistance');
  const saved=window[key];
  const el=saved?.el;
  if(!saved || saved.requestId!==requestId || !saved.valid?.() || !el?.isConnected ||
     !saved.editable || el.disabled || el.readOnly) return false;
  if(el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
    const start=saved?.start ?? el.selectionStart ?? el.value.length;
    const end=saved?.end ?? el.selectionEnd ?? start;
    if(saved && el.value.slice(start,end)!==saved.text) return false;
    el.focus(); el.setSelectionRange(start,end);
    if(!document.execCommand('insertText',false,replacement)) {
      el.setRangeText(replacement,start,end,'end');
      el.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertReplacementText',data:replacement}));
    }
    window[key]=null;
    return true;
  }
  if(el.isContentEditable) {
    el.focus();
    const selection=window.getSelection();
    if(saved?.range) {
      if(saved.range.toString()!==saved.text) return false;
      selection.removeAllRanges(); selection.addRange(saved.range);
    }
    const replaced=document.execCommand('insertText',false,replacement);
    if(replaced) window[key]=null;
    return replaced;
  }
  return false;
})
)JS";

class RuntimeApp : public CefApp, public CefBrowserProcessHandler {
public:
#ifdef ATLAS_CHROMIUM_HOST
  CefRefPtr<CefRequestContextHandler> GetDefaultRequestContextHandler() override {
    return gShields ? new LocalSpellingContext() : nullptr;
  }
#endif
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  void OnContextInitialized() override {
    ConfigureLocalSpelling(CefRequestContext::GetGlobalContext());
  }
  void OnBeforeCommandLineProcessing(const CefString& type, CefRefPtr<CefCommandLine> line) override {
    // A native SwiftUI/AppKit shell owns all browser chrome.
    line->AppendSwitchWithValue("disable-features", "ChromeWhatsNewUI,ChromeBrowserCloudManagement");
    line->AppendSwitch("no-first-run");
    line->AppendSwitch("disable-background-networking");
    // Let Chromium choose supported hardware by default. This switch must be
    // supplied before its GPU service starts, and applies to every profile.
    NSNumber *acceleration = [NSUserDefaults.standardUserDefaults objectForKey:@"Atlas.hardwareAcceleration"];
    if (acceleration && !acceleration.boolValue) line->AppendSwitch("disable-gpu");
    if (gMeshPort) {
      // One mandatory HTTP proxy for pages, downloads and WebSockets. The
      // gateway resolves site names. Do not bypass it for local destinations,
      // WebRTC UDP, or browser-side QUIC (MEN has its own QUIC transport).
      line->AppendSwitchWithValue("proxy-server", "http://127.0.0.1:" + std::to_string(gMeshPort));
      line->AppendSwitchWithValue("proxy-bypass-list", "<-loopback>");
      line->AppendSwitchWithValue("host-resolver-rules", "MAP * ~NOTFOUND, EXCLUDE 127.0.0.1");
      line->AppendSwitch("disable-quic");
      line->AppendSwitchWithValue("force-webrtc-ip-handling-policy", "disable_non_proxied_udp");
    }
    // The integration test uses only generated HTML and a disposable profile.
#if defined(ATLAS_ISOLATION_TEST)
    line->AppendSwitch("use-mock-keychain");
#if defined(ATLAS_CHROMIUM_HOST)
    // The XPC service does not inherit the benchmark launcher's arguments.
    // Match Chrome's scripted window.open policy only in the disposable benchmark.
    if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"test.local.atlas.benchmark.host"])
      line->AppendSwitch("disable-popup-blocking");
#endif
#if defined(ATLAS_CIRCUIT_PROBE)
    // Only this disposable probe removes the default localhost bypass. The
    // loopback canary must fail if the circuit rejects a numerical target.
    line->AppendSwitchWithValue("proxy-server", "socks5://127.0.0.1:" + std::to_string(gCircuitPort));
    line->AppendSwitchWithValue("proxy-bypass-list", "<-loopback>");
    line->AppendSwitchWithValue("host-resolver-rules", "MAP * ~NOTFOUND, EXCLUDE 127.0.0.1");
    line->AppendSwitch("disable-quic");
    line->AppendSwitchWithValue("force-webrtc-ip-handling-policy", "disable_non_proxied_udp");
#endif
#elif !defined(ATLAS_CHROMIUM_HOST)
    if (IsEngineSmoke()) line->AppendSwitch("use-mock-keychain");
#endif
  }
  void OnScheduleMessagePumpWork(int64_t delay_ms) override {
    int64_t delay = std::max<int64_t>(0, std::min<int64_t>(delay_ms, 1000));
    int64_t now = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
    uint64_t generation;
    {
      std::lock_guard<std::mutex> lock(gPumpMutex);
      if (gNextPumpTime != 0 && now + delay >= gNextPumpTime) return;
      gNextPumpTime = now + delay;
      generation = ++gPumpGeneration;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      {
        std::lock_guard<std::mutex> lock(gPumpMutex);
        if (generation != gPumpGeneration.load()) return;
        gNextPumpTime = 0;
      }
      if (gStarted && !gShuttingDown) PumpChromiumWork();
    });
  }
private:
  IMPLEMENT_REFCOUNTING(RuntimeApp);
};
CefRefPtr<RuntimeApp> gApp;
class BrowserClient;
}

@interface NCChromiumView () {
  CefRefPtr<BrowserClient> _client;
  NSString *_pendingURL;
#ifdef ATLAS_CHROMIUM_HOST
  NSString *_deferredNavigation;
#endif
  BOOL _creating;
  BOOL _closed;
  double _zoomLevel;
  BOOL _audioMuted;
  BOOL _profileConfigurationValid;
  BOOL _isPopup;
  void (^_resourceSleepCompletion)(BOOL);
  BOOL (^_resourceSleepEligibility)(void);
  BOOL _resourceSleepClosing;
  uint64_t _resourceSleepGeneration;
}
@property(nonatomic, readwrite, copy) NSString *pageURL;
@property(nonatomic, readwrite, copy) NSString *pageTitle;
@property(nonatomic, readwrite) BOOL isLoading;
@property(nonatomic, readwrite) BOOL canGoBack;
@property(nonatomic, readwrite) BOOL canGoForward;
@property(nonatomic, readwrite) double estimatedProgress;
@property(nonatomic, readwrite) BOOL browserReady;
@property(nonatomic, readwrite) BOOL privateBrowsing;
@property(nonatomic, readwrite, copy) NSString *profileIdentifier;
@property(nonatomic, readwrite, copy) NSString *assistanceRequestKind;
- (void)notifyState;
- (void)browserCreated;
- (void)browserClosed;
- (void)notifyURL:(NSString *)url;
- (void)notifyTitle:(NSString *)title;
- (void)notifyLoading:(BOOL)loading back:(BOOL)back forward:(BOOL)forward;
- (void)notifyProgress:(double)progress;
- (void)notifyError:(NSString *)error;
- (void)notifyNewTab:(NSString *)url;
- (void)notifyDownload:(NSDictionary *)download;
- (void)notifyMatches:(NSInteger)count active:(NSInteger)active;
- (void)notifyAssistance:(NSString *)text editable:(BOOL)editable kind:(NSString *)kind;
- (BOOL)isClosingForResourceSleep;
- (void)resourceSleepRefused;
- (CefRefPtr<BrowserClient>)prepareForPopup:(NSString *)key;
- (void)popupCreationAborted;
- (BOOL)canAttachPopup;
- (void)attachPopup:(NCChromiumView *)popup;
@end

namespace {
#ifdef ATLAS_NATIVE_ACTION_TESTS
// Compiled only by script/tests/test_atlas_browser_actions.sh.
extern NSPasteboard *FixtureImagePasteboard();
extern bool HandleFixtureImageMenu(CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel>,
                                    CefRefPtr<CefRunContextMenuCallback>);
#endif
NSPasteboard *ImagePasteboard() {
#ifdef ATLAS_NATIVE_ACTION_TESTS
  return FixtureImagePasteboard();
#else
  return NSPasteboard.generalPasteboard;
#endif
}
enum class ImageSource { none, web, inlineImage };
ImageSource ContextImageSource(CefRefPtr<CefContextMenuParams> params) {
  if (params->GetMediaType() != CM_MEDIATYPE_IMAGE || !params->HasImageContents()) return ImageSource::none;
  auto source = params->GetSourceUrl();
  CefURLParts parts;
  if (!CefParseURL(source, parts)) return ImageSource::none;
  auto scheme = CefString(&parts.scheme).ToString();
  if ((scheme == "https" || scheme == "http") && !CefString(&parts.host).empty()
      && CefString(&parts.username).empty() && CefString(&parts.password).empty()) return ImageSource::web;
  if (scheme == "blob" || (scheme == "data" && [NS(source).lowercaseString hasPrefix:@"data:image/"]))
    return ImageSource::inlineImage;
  return ImageSource::none;
}

void ShowImageError(NSWindow *window, NSString *message) {
  if (!window || window.attachedSheet) return;
  NSAlert *alert = [NSAlert new];
  alert.messageText = message;
  alert.informativeText = @"Try opening the original image and repeating the action.";
  [alert beginSheetModalForWindow:window completionHandler:nil];
}

// Chromium decodes with its own renderer and the originating profile's network
// context, including private tabs. No URLs are fetched separately via AppKit.
class ImageAction : public CefDownloadImageCallback {
public:
  ImageAction(NCChromiumView *owner, bool save) : owner_(owner), save_(save) {
    if (!save_) pasteboardChanges_ = ImagePasteboard().changeCount;
  }
  void OnDownloadImageFinished(const CefString&, int, CefRefPtr<CefImage> image) override {
    NCChromiumView *owner = owner_;
    if (!owner || !owner.browserReady || gShuttingDown) return;
    int width = 0, height = 0;
    float scale = 0;
    CefRefPtr<CefBinaryValue> png;
    if (image && image->GetRepresentationInfo(1, scale, width, height) && width > 0 && height > 0 &&
        static_cast<int64_t>(width) * height <= 64 * 1024 * 1024)
      png = image->GetAsPNG(scale, true, width, height);
    if (!png || !png->GetSize()) {
#ifdef ATLAS_CHROMIUM_HOST
      [owner.atViewport send:@"imageError" body:nil];
#else
      ShowImageError(owner.window, save_ ? @"Meridian couldn't save this image." : @"Meridian couldn't copy this image.");
#endif
      return;
    }
    NSMutableData *data = [NSMutableData dataWithLength:png->GetSize()];
    if (png->GetData(data.mutableBytes, data.length, 0) != data.length) return;
    if (!save_) {
      NSPasteboard *board = ImagePasteboard();
      // A more recent user copy always wins over a slow image response.
      if (board.changeCount != pasteboardChanges_) return;
      [board clearContents];
      [board setData:data forType:NSPasteboardTypePNG];
#ifdef ATLAS_CHROMIUM_HOST
    } else if (owner.atViewport) {
      [owner.atViewport saveImage:data];
#endif
    } else if (owner.window) {
      // A blob URL is renderer-local. Keep it out of downloads and history.
      NSSavePanel *panel = [NSSavePanel savePanel];
      panel.nameFieldStringValue = @"Image.png";
      panel.extensionHidden = NO;
      [panel beginSheetModalForWindow:owner.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK) return;
        if (![panel.URL.pathExtension.lowercaseString isEqualToString:@"png"]) {
          ShowImageError(owner.window, @"Choose a file name ending in .png.");
          return;
        }
        if (![data writeToURL:panel.URL options:NSDataWritingAtomic error:nil])
          ShowImageError(owner.window, @"Meridian couldn't save this image.");
      }];
    }
  }
private:
  __weak NCChromiumView *owner_;
  bool save_;
  NSInteger pasteboardChanges_ = 0;
  IMPLEMENT_REFCOUNTING(ImageAction);
};

void AbortPendingPopup(NSString *key) {
  NCChromiumView *popup = gPendingPopupViews[key];
  [gPendingPopupViews removeObjectForKey:key];
  [popup popupCreationAborted];
}
class TextVisitor : public CefStringVisitor {
public:
  explicit TextVisitor(void (^completion)(NSString *)) : completion_([completion copy]) {}
  void Visit(const CefString& string) override {
    NSString *text = NS(string);
    auto completion = completion_;
    dispatch_async(dispatch_get_main_queue(), ^{ completion(text); });
  }
private:
  void (^completion_)(NSString *);
  IMPLEMENT_REFCOUNTING(TextVisitor);
};

class CloseCancelledBrowser final : public CefTask {
public:
  static void post(CefRefPtr<CefBrowser> browser) {
    if (CefPostTask(TID_UI, new CloseCancelledBrowser(browser))) return;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (gStarted && browser->IsValid()) browser->GetHost()->CloseBrowser(true);
    });
  }
  void Execute() override {
    CEF_REQUIRE_UI_THREAD();
    if (browser_->IsValid()) browser_->GetHost()->CloseBrowser(true);
  }
private:
  explicit CloseCancelledBrowser(CefRefPtr<CefBrowser> browser) : browser_(browser) {}
  CefRefPtr<CefBrowser> browser_;
  IMPLEMENT_REFCOUNTING(CloseCancelledBrowser);
};

class BrowserClient : public CefClient,
#ifdef ATLAS_CHROMIUM_HOST
                      public CefRenderHandler,
                      public CefDialogHandler,
#endif
                      public CefLifeSpanHandler,
                      public CefDisplayHandler,
                      public CefLoadHandler,
                      public CefRequestHandler,
                      public CefDownloadHandler,
                      public CefFindHandler,
                      public CefContextMenuHandler,
                      public CefJSDialogHandler,
                      public CefDevToolsMessageObserver {
public:
  explicit BrowserClient(NCChromiumView *owner) : owner_(owner), creatingOwner_(owner) { ++gPendingBrowserCount; }
#ifdef ATLAS_CHROMIUM_HOST
#include "../ChromiumIsolation/RenderHandler.inc"
  // Published by the UI thread and read by CEF's IO thread.
  std::shared_ptr<ShieldPage> shieldPage_;
  uint64_t shieldCount() const {
    auto page = std::atomic_load(&shieldPage_);
    return page ? page->blocked.load() : 0;
  }
  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
      bool, bool, const CefString& initiator, bool&) override {
    return FilterRequest(browser, frame, request, initiator, std::atomic_load(&shieldPage_));
  }
#endif
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefBrowser> browser() { return browser_; }
  void detach() { owner_ = nil; }
  void creationFailed() {
    if (awaitingCreation_) { --gPendingBrowserCount; awaitingCreation_ = false; }
    creatingOwner_ = nil;
  }
  void retainOwnerForClose(NCChromiumView *owner) { closingOwner_ = owner; }
  void setPopupCreationKey(NSString *key) { popupCreationKey_ = key; }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    if (awaitingCreation_) { --gPendingBrowserCount; awaitingCreation_ = false; }
    browser_ = browser;
    if (popupCreationKey_) { [gPendingPopupViews removeObjectForKey:popupCreationKey_]; popupCreationKey_ = nil; }
    ++gBrowserCount;
    // A tab may have been dismissed while CreateBrowser was pending. Don't
    // install observers or tear down a browser inside its creation callback.
    // CEF still has work to do after OnAfterCreated returns. The close hold
    // keeps the parent alive until OnBeforeClose balances the live count.
    if (!owner_ || closingOwner_) {
      creatingOwner_ = nil;
      CloseCancelledBrowser::post(browser);
      return;
    }
    ConfigureLocalSpelling(browser->GetHost()->GetRequestContext());
    browser->GetHost()->SetAccessibilityState(STATE_ENABLED);
    registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
    enableWebAudioInspection();
    [owner_ browserCreated];
#ifdef ATLAS_CHROMIUM_HOST
    if (owner_ && !gShuttingDown) [owner_ atUpdateGeometry:nil];
#endif
    creatingOwner_ = nil;
  }
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
#ifdef ATLAS_CHROMIUM_HOST
    if (browser->GetHost()->IsWindowRenderingDisabled()) return false;
#endif
    // Destroy only this embedded tab. CEF's default closes the top-level window.
    NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    dispatch_async(dispatch_get_main_queue(), ^{
      @autoreleasepool {
        NSWindow *window = child.window;
        NSResponder *responder = window.firstResponder;
        if ([responder isKindOfClass:NSView.class] && [(NSView *)responder isDescendantOf:child]) [window makeFirstResponder:nil];
        [child removeFromSuperview];
      }
    });
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    NSString *prefix = [NSString stringWithFormat:@"%d:", browser->GetIdentifier()];
    for (NSString *key in gPendingPopupViews.allKeys) if ([key hasPrefix:prefix]) AbortPendingPopup(key);
#ifdef ATLAS_CHROMIUM_HOST
    atCancel();
#endif
    registration_ = nullptr;
    activeDownloads_.clear();
    editingFrame_ = nullptr;
    editingRequestID_ = nil;
    ++assistanceGeneration_;
    browser_ = nullptr;
    --gBrowserCount;
    for (auto& [key, completion] : evaluations_) completion(nil, EngineError(@"The tab was closed."));
    evaluations_.clear();
    clipRequests_.clear();
    visualRequests_.clear();
    NCChromiumView *owner = owner_;
    [owner browserClosed];
    closingOwner_ = nil; creatingOwner_ = nil;
  }
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                     int popup_id, const CefString& target_url,
                     const CefString& target_frame_name, WindowOpenDisposition disposition,
                     bool user_gesture, const CefPopupFeatures& features,
                     CefWindowInfo& windowInfo, CefRefPtr<CefClient>& client,
                     CefBrowserSettings& settings, CefRefPtr<CefDictionaryValue>& extra_info,
                     bool* no_javascript_access) override {
    CEF_REQUIRE_UI_THREAD();
    if (![owner_ canAttachPopup]) return true;
    NCChromiumView *popup = [[NCChromiumView alloc] initWithFrame:owner_.bounds privateBrowsing:owner_.privateBrowsing profileIdentifier:owner_.profileIdentifier];
    NSString *url = NS(target_url);
    [popup loadURL:url.length ? url : @"about:blank"];
    NSString *key = [NSString stringWithFormat:@"%d:%d", browser->GetIdentifier(), popup_id];
    client = [popup prepareForPopup:key];
#ifdef ATLAS_CHROMIUM_HOST
    windowInfo.SetAsWindowless(nullptr);
    windowInfo.shared_texture_enabled = owner_.atViewport.accelerated;
    settings.windowless_frame_rate = owner_.atViewport.frameRate;
#else
    windowInfo.SetAsChild((__bridge void *)popup, CefRect(0, 0, std::max(1, (int)popup.bounds.size.width), std::max(1, (int)popup.bounds.size.height)));
#endif
    windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    gPendingPopupViews[key] = popup;
    [owner_ attachPopup:popup];
    return false;
  }
  void OnBeforePopupAborted(CefRefPtr<CefBrowser> browser, int popup_id) override {
    AbortPendingPopup([NSString stringWithFormat:@"%d:%d", browser->GetIdentifier(), popup_id]);
  }
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        const CefString& target_url, WindowOpenDisposition disposition,
                        bool user_gesture) override {
    if (disposition == CEF_WOD_NEW_FOREGROUND_TAB || disposition == CEF_WOD_NEW_BACKGROUND_TAB ||
        disposition == CEF_WOD_NEW_WINDOW || disposition == CEF_WOD_NEW_POPUP) {
      [owner_ notifyNewTab:NS(target_url)];
      return true;
    }
    return false;
  }
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString& url) override {
    if (frame->IsMain()) [owner_ notifyURL:NS(url)];
  }
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override {
    [owner_ notifyTitle:NS(title)];
  }
  void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override {
    [owner_ notifyProgress:progress];
  }
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool loading,
                           bool back, bool forward) override {
    [owner_ notifyLoading:loading back:back forward:forward];
  }
  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
    frame->ExecuteJavaScript(kTrackUserEditingScript, frame->GetURL(), 0);
    frame->ExecuteJavaScript(kCaptureEditorScript, frame->GetURL(), 0);
    if (frame->IsMain()) enableWebAudioInspection();
#ifdef ATLAS_CHROMIUM_HOST
    if (!frame->IsMain()) ApplyCosmetics(frame);
#endif
  }
  void OnDocumentAvailableInMainFrame(CefRefPtr<CefBrowser> browser) override {
    auto frame = browser->GetMainFrame();
#ifdef ATLAS_CHROMIUM_HOST
    ApplyCosmetics(frame);
#endif
    frame->ExecuteJavaScript(kTrackUserEditingScript, frame->GetURL(), 0);
  }
  void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType transition) override {
    if (!frame->IsMain()) return;
#ifdef ATLAS_CHROMIUM_HOST
    if (gShields) {
      __weak NCChromiumView *view = owner_;
      std::atomic_store(&shieldPage_, std::make_shared<ShieldPage>(^{ [view notifyState]; }));
    }
    [owner_.atViewport beginDocument];
    [owner_ notifyState];
#endif
    invalidateResourceInspection(); webAudioInspectionReady_ = false;
  }
  void OnMediaAccessChange(CefRefPtr<CefBrowser> browser, bool video, bool audio) override {
    hasMediaAccess_ = video || audio; invalidateResourceInspection();
  }
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString& message,
                            bool reload, CefRefPtr<CefJSDialogCallback> callback) override {
    if (![owner_ isClosingForResourceSleep]) {
#ifdef ATLAS_CHROMIUM_HOST
      return atDialog(owner_.pageURL,@"unload",@"Changes you made may not be saved.",@"",callback);
#else
      return false;
#endif
    }
    NCChromiumView *owner = owner_;
    callback->Continue(false, CefString()); [owner resourceSleepRefused];
    closingOwner_ = nil;
    return true;
  }
  void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                           CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model) override {
    const auto source = ContextImageSource(params);
    if (source != ImageSource::none) {
      if (model->GetCount() > 0) model->AddSeparator();
      if (source == ImageSource::web) model->AddItem(kOpenImageCommand, "Open Image in New Tab");
      model->AddItem(kSaveImageCommand, "Save Image As…");
      model->AddItem(kCopyImageCommand, "Copy Image");
      model->AddItem(kCopyImageAddressCommand, "Copy Image Address");
    }
    NSString *selection = NS(params->GetSelectionText());
    if (!selection.length && !params->IsEditable()) return;
    // The DOM event listener already captured the exact right-clicked editor.
    if (model->GetCount() > 0) model->AddSeparator();
    if (selection.length) model->AddItem(kAskSelectionCommand, "Ask Dot about selection");
    model->AddItem(kImproveWritingCommand, "Improve writing");
    model->AddItem(kFixSpellingCommand, "Fix spelling");
  }
  bool RunContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model,
                      CefRefPtr<CefRunContextMenuCallback> callback) override {
#ifdef ATLAS_CHROMIUM_HOST
    return atMenu(model, params, callback);
#else
#ifdef ATLAS_NATIVE_ACTION_TESTS
    if (HandleFixtureImageMenu(params, model, callback)) return true;
#endif
    // Generated-fixture smoke only. Exercise CEF's actual hit testing, menu,
    // command dispatch and dictionary without automating the user's browser.
    if (!IsEngineSmoke() || !getenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND")) return false;
    auto context = browser->GetHost()->GetRequestContext();
    auto basic = context->GetPreference("browser.enable_spellchecking");
    auto cloud = context->GetPreference("spellcheck.use_spelling_service");
    auto dictionaries = context->GetPreference("spellcheck.dictionaries");
    std::vector<CefString> suggestions;
    params->GetDictionarySuggestions(suggestions);
    NSDictionary *state = @{@"spellEnabled":@(params->IsSpellCheckEnabled()),
      @"basicEnabled":@(basic && basic->GetBool()), @"cloudEnabled":@(cloud && cloud->GetBool()),
      @"hasSpellingAction":@(model->GetIndexOf(kFixSpellingCommand) >= 0),
      @"dictionaryCount":@(dictionaries && dictionaries->GetList() ? dictionaries->GetList()->GetSize() : 0),
      @"suggestionCount":@(suggestions.size()),
      @"misspelledWordPresent":@(!params->GetMisspelledWord().empty()),
      @"hasNativeSuggestions":@(model->GetIndexOf(MENU_ID_SPELLCHECK_SUGGESTION_0) >= 0)};
    NSData *json = [NSJSONSerialization dataWithJSONObject:state options:0 error:nil];
    NSString *script = [@"window.__ctosSpellSmoke=" stringByAppendingString:[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
    frame->ExecuteJavaScript(CS(script), frame->GetURL(), 0);
    const char *requested = getenv("NATIVE_CHROME_SMOKE_WRITING_COMMAND");
    int command = strcmp(requested, "rewrite") == 0 ? kImproveWritingCommand : kFixSpellingCommand;
    if (model->GetIndexOf(command) >= 0) callback->Continue(command, EVENTFLAG_NONE);
    else callback->Cancel();
    return true;
#endif
  }
  bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                            CefRefPtr<CefContextMenuParams> params, int command,
                            EventFlags flags) override {
    if (command >= kCopyImageCommand && command <= kOpenImageCommand) {
      const auto source = ContextImageSource(params);
      if (!owner_ || source == ImageSource::none || !frame->IsValid()) return true;
      auto url = params->GetSourceUrl();
      if (command == kOpenImageCommand) {
        if (source == ImageSource::web) [owner_ notifyNewTab:NS(url)];
      } else if (command == kCopyImageAddressCommand) {
        NSPasteboard *board = ImagePasteboard();
        [board clearContents];
        [board setString:NS(url) forType:NSPasteboardTypeString];
      } else if (command == kSaveImageCommand && source == ImageSource::web) {
        // Preserve original bytes, animation and file format through the usual
        // save dialog and Atlas download progress flow.
        browser->GetHost()->StartDownload(url);
      } else {
        browser->GetHost()->DownloadImage(url, false, 0, false, new ImageAction(owner_, command == kSaveImageCommand));
      }
      return true;
    }
    if (command != kAskSelectionCommand && command != kImproveWritingCommand && command != kFixSpellingCommand) return false;
    editingFrame_ = nullptr;
    editingRequestID_ = nil;
    const uint64_t generation = ++assistanceGeneration_;
    NSString *kind = command == kFixSpellingCommand ? @"spell" : command == kImproveWritingCommand ? @"rewrite" : @"ask";
    NSString *selection = NS(params->GetSelectionText());
    BOOL editable = params->IsEditable();
    if (!frame->IsMain()) {
      // Main-world inspection belongs to the frame that owns the editor. The
      // bridge currently evaluates in the main frame, so editable subframes
      // fail closed instead of sending unverified credential-field text.
      if (editable) {
        [owner_ notifyError:@"Writing assistance is unavailable in embedded editors."];
        return true;
      }
      [owner_ notifyAssistance:selection editable:editable kind:kind];
      return true;
    }
    NSString *requestID = NSUUID.UUID.UUIDString;
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[requestID] options:0 error:nil];
    NSString *literal = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *expression = [NSString stringWithFormat:@"(()=>{const s=window[Symbol.for('nativechrome.editing.selection')];if(!s||s.sensitive||!s.valid?.())return {sensitive:true};window[Symbol.for('nativechrome.editing.assistance')]={...s,range:s.range?.cloneRange(),requestId:%@[0]};return {text:s.text||'',editable:!!s.editable,sensitive:false}})()", literal];
    CefRefPtr<BrowserClient> self(this);
    evaluate(expression, ^(id value, NSError *error) {
      if (generation != self->assistanceGeneration_ || !self->browser_ || !frame->IsValid()) return;
      if (error || ![value isKindOfClass:NSDictionary.class] || [value[@"sensitive"] boolValue]) {
        [self->owner_ notifyError:@"Writing assistance is unavailable in sensitive fields or this editor."];
        return;
      }
      self->editingFrame_ = frame;
      self->editingRequestID_ = requestID;
      NSString *text = [value[@"text"] isKindOfClass:NSString.class] ? value[@"text"] : @"";
      // The captured range, rather than a later focused field, is authoritative.
      [self->owner_ notifyAssistance:text editable:editable && [value[@"editable"] boolValue] kind:kind];
    });
    return true;
  }
  void replaceSelection(NSString *text) {
    CefRefPtr<CefFrame> frame = editingFrame_;
    if (!frame || !frame->IsValid() || !editingRequestID_.length) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[text, editingRequestID_] options:0 error:nil];
    NSString *literal = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:@"%s(...%@)", kReplaceEditorFunction, literal];
    frame->ExecuteJavaScript(CS(script), frame->GetURL(), 0);
  }
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                   ErrorCode code, const CefString& text, const CefString& failed_url) override {
    if (!frame->IsMain() || code == ERR_ABORTED) return;
    [owner_ notifyError:[NSString stringWithFormat:@"%@ (%d)", NS(text), (int)code]];
  }
  bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                         const CefString& suggested_name,
                         CefRefPtr<CefBeforeDownloadCallback> callback) override {
    activeDownloads_.try_emplace(item->GetId()); invalidateResourceInspection();
#ifdef ATLAS_CHROMIUM_HOST
    return atDownload(callback, suggested_name);
#else
    // Chromium presents its native save dialog, so every download has a chosen destination.
    NSString *downloads = NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [downloads stringByAppendingPathComponent:NS(suggested_name).lastPathComponent];
    callback->Continue(CS(path), true);
    return true;
#endif
  }
  void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                          CefRefPtr<CefDownloadItemCallback> callback) override {
    if (item->IsInProgress()) activeDownloads_[item->GetId()] = callback;
    else activeDownloads_.erase(item->GetId());
    invalidateResourceInspection();
    NSDictionary *info = @{@"id": @(item->GetId()), @"name": NS(item->GetSuggestedFileName()),
      @"path": NS(item->GetFullPath()), @"url": NS(item->GetURL()),
      @"percent": @(item->GetPercentComplete()), @"receivedBytes": @(item->GetReceivedBytes()),
      @"totalBytes": @(item->GetTotalBytes()), @"complete": @(item->IsComplete()),
      @"interrupted": @(item->IsInterrupted()), @"paused": @(item->IsPaused()),
      @"speed": @(item->GetCurrentSpeed()),
      @"cancelled": @(item->IsCanceled()), @"inProgress": @(item->IsInProgress())};
    [owner_ notifyDownload:info];
  }
  bool controlDownload(NSInteger identifier, void (CefDownloadItemCallback::*action)()) {
    if (!browser_ || identifier < 0 || identifier > UINT32_MAX) return false;
    auto found = activeDownloads_.find(static_cast<uint32_t>(identifier));
    if (found == activeDownloads_.end() || !found->second) return false;
    // Retain the callback across potential synchronous OnDownloadUpdated calls.
    auto callback = found->second;
    (callback.get()->*action)();
    return true;
  }
  void OnFindResult(CefRefPtr<CefBrowser> browser, int identifier, int count,
                    const CefRect& selection_rect, int active, bool finalUpdate) override {
    [owner_ notifyMatches:count active:active];
  }
  // These fixed queries are host-only. The XPC caller cannot supply a CDP
  // method, frame identifier, expression, or isolated context.
  void visualQuery(const char *method, CefRefPtr<CefDictionaryValue> params, void (^completion)(NSDictionary *)) {
    if (!browser_ || !browser_->IsValid() || browser_->IsLoading()) { completion(nil); return; }
    int identifier = ++nextEvaluation_;
    visualRequests_.insert(identifier);
    evaluations_[identifier] = [^(id result, NSError *error) { completion(error ? nil : result); } copy];
    browser_->GetHost()->ExecuteDevToolsMethod(identifier, method, params);
    CefRefPtr<BrowserClient> self(this);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (!self->visualRequests_.erase(identifier)) return;
      self->evaluations_.erase(identifier);
      completion(nil);
    });
  }
  void visualContext(void (^completion)(int)) {
    CefRefPtr<BrowserClient> self(this);
    visualQuery("Page.getFrameTree", nullptr, ^(NSDictionary *result) {
      NSString *frame = result[@"frameTree"][@"frame"][@"id"];
      if (![frame isKindOfClass:NSString.class] || !frame.length) { completion(0); return; }
      auto params = CefDictionaryValue::Create();
      params->SetString("frameId", CS(frame));
      params->SetString("worldName", "AtlasVisualInspection");
      self->visualQuery("Page.createIsolatedWorld", params, ^(NSDictionary *world) {
        NSNumber *context = world[@"executionContextId"];
        completion([context isKindOfClass:NSNumber.class] ? context.intValue : 0);
      });
    });
  }
  void visualAllowed(int context, void (^completion)(BOOL)) {
    if (context <= 0) { completion(NO); return; }
    auto params = CefDictionaryValue::Create();
    params->SetInt("contextId", context);
    params->SetString("expression", kVisualSafetyScript);
    params->SetDouble("timeout", 600);
    params->SetBool("returnByValue", true);
    visualQuery("Runtime.evaluate", params, ^(NSDictionary *result) {
      id flag = result[@"result"][@"value"];
      completion(!result[@"exceptionDetails"] && flag == (__bridge id)kCFBooleanTrue);
    });
  }
  void evaluate(NSString *expression, void (^completion)(id, NSError *), bool clipImage = false) {
    if (!browser_) { completion(nil, EngineError(@"The page is not ready.")); return; }
    int identifier = ++nextEvaluation_;
    evaluations_[identifier] = [completion copy];
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    if (clipImage) {
      clipRequests_[identifier] = true;
      params->SetString("format", "jpeg");
      params->SetInt("quality", 90);
      params->SetBool("fromSurface", true);
      params->SetBool("captureBeyondViewport", false);
      browser_->GetHost()->ExecuteDevToolsMethod(identifier, "Page.captureScreenshot", params);
    } else {
      params->SetString("expression", CS(expression));
      params->SetBool("returnByValue", true);
      params->SetBool("awaitPromise", true);
      params->SetDouble("timeout", 10000);
      browser_->GetHost()->ExecuteDevToolsMethod(identifier, "Runtime.evaluate", params);
    }
    CefRefPtr<BrowserClient> self(this);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      auto found = self->evaluations_.find(identifier);
      if (found != self->evaluations_.end()) {
        auto cb = found->second;
        self->evaluations_.erase(found);
        self->clipRequests_.erase(identifier);
        cb(nil, EngineError(@"The page took too long to respond."));
      }
    });
  }
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int identifier, bool success,
                               const void *result, size_t size) override {
    if (identifier == webAudioEnableID_) {
      webAudioEnableID_ = 0; webAudioInspectionReady_ = success; invalidateResourceInspection(); return;
    }
    auto found = evaluations_.find(identifier);
    if (found == evaluations_.end()) return;
    auto completion = found->second;
    evaluations_.erase(found);
    if (visualRequests_.erase(identifier)) {
      id response = success && size && size <= 512*1024 ?
          [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:result length:size] options:0 error:nil] : nil;
      NSDictionary *value = [response isKindOfClass:NSDictionary.class] ? response : nil;
      dispatch_async(dispatch_get_main_queue(), ^{ completion(value, nil); });
      return;
    }
    if (clipRequests_.erase(identifier)) {
      NSData *bytes = nil;
      if (success && size < 7*1024*1024) {
        id payload = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:result length:size] options:0 error:nil];
        NSString *base64 = [payload isKindOfClass:NSDictionary.class] ? payload[@"data"] : nil;
        if ([base64 isKindOfClass:NSString.class]) bytes = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
      }
      if (!bytes.length || bytes.length > 5*1024*1024) bytes = nil;
      dispatch_async(dispatch_get_main_queue(), ^{
        completion(bytes, bytes ? nil : EngineError(@"Could not capture the visible page."));
      });
      return;
    }
    NSData *data = [NSData dataWithBytes:result length:size];
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSDictionary *remote = [json[@"result"] isKindOfClass:[NSDictionary class]] ? json[@"result"] : @{};
    if (!success || json[@"exceptionDetails"]) {
      NSString *message = json[@"exceptionDetails"][@"text"] ?: json[@"message"] ?: @"JavaScript evaluation failed.";
      dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, EngineError(message)); });
    } else {
      id value = remote[@"value"] ?: [NSNull null];
      dispatch_async(dispatch_get_main_queue(), ^{ completion(value, nil); });
    }
  }
  void OnDevToolsEvent(CefRefPtr<CefBrowser> browser, const CefString& method,
                      const void *params, size_t size) override {
    const auto name = method.ToString();
    if (name != "WebAudio.contextCreated" && name != "WebAudio.contextChanged" && name != "WebAudio.contextWillBeDestroyed") return;
    NSData *data = [NSData dataWithBytes:params length:size];
    NSDictionary *value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (name == "WebAudio.contextWillBeDestroyed") {
      NSString *identifier = value[@"contextId"];
      if ([identifier isKindOfClass:NSString.class]) audioContexts_.erase(identifier.UTF8String);
    } else {
      NSDictionary *context = value[@"context"];
      NSString *identifier = context[@"contextId"], *state = context[@"contextState"];
      if ([identifier isKindOfClass:NSString.class] && [state isKindOfClass:NSString.class]) audioContexts_[identifier.UTF8String] = state.UTF8String;
      else webAudioInspectionReady_ = false;
    }
    invalidateResourceInspection();
  }
  void OnDevToolsAgentDetached(CefRefPtr<CefBrowser> browser) override {
    webAudioInspectionReady_ = false; webAudioEnableID_ = 0; invalidateResourceInspection();
  }
  void invalidateResourceInspection() { ++resourceRevision_; lastSafeToken_ = nil; }
  bool hasWebAudio() const {
    // Suspended contexts may resume in the background; retain them until closed.
    for (const auto& [id, state] : audioContexts_) if (state != "closed") return true;
    return false;
  }
  void enableWebAudioInspection() {
    if (!browser_) return;
    webAudioInspectionReady_ = false; webAudioEnableID_ = ++nextEvaluation_;
    browser_->GetHost()->ExecuteDevToolsMethod(webAudioEnableID_, "WebAudio.enable", nullptr);
  }
  bool validResourceToken(NSString *token) const {
    return browser_ && browser_->IsValid() && !browser_->IsLoading() && webAudioInspectionReady_
      && !hasMediaAccess_ && activeDownloads_.empty() && !hasWebAudio()
      && token.length && [lastSafeToken_ isEqualToString:token] && lastSafeRevision_ == resourceRevision_;
  }
  void inspectResources(void (^completion)(NSDictionary *, NSError *)) {
    if (!browser_) { completion(@{}, EngineError(@"The page is not ready.")); return; }
    const uint64_t revision = resourceRevision_;
    CefRefPtr<BrowserClient> self(this);
    evaluate(@(kResourceSafetyScript), ^(id value, NSError *error) {
      if (error || ![value isKindOfClass:NSDictionary.class] || !self->browser_) { completion(@{}, error ?: EngineError(@"Page activity is unavailable.")); return; }
      const BOOL known = [value[@"known"] boolValue] && self->webAudioInspectionReady_ && revision == self->resourceRevision_ && !self->browser_->IsLoading();
      NSString *token = NSUUID.UUID.UUIDString;
      NSMutableDictionary *snapshot = [value mutableCopy];
      snapshot[@"known"] = @(known); snapshot[@"capturedMedia"] = @(self->hasMediaAccess_);
      snapshot[@"downloading"] = @(!self->activeDownloads_.empty()); snapshot[@"webAudio"] = @(self->hasWebAudio());
      snapshot[@"token"] = token;
      if (known && ![value[@"playingMedia"] boolValue] && ![value[@"unsavedForm"] boolValue] && ![value[@"editable"] boolValue]
          && !self->hasMediaAccess_ && self->activeDownloads_.empty() && !self->hasWebAudio()) {
        self->lastSafeToken_ = token; self->lastSafeRevision_ = self->resourceRevision_;
      }
      completion(snapshot, nil);
    });
  }
private:
  __weak NCChromiumView *owner_;
  // CEF stores the native parent as a raw pointer. Keep it alive until async
  // creation/close is acknowledged; release these temporary holds otherwise.
  NCChromiumView *creatingOwner_ = nil;
  NCChromiumView *closingOwner_ = nil;
  NSString *popupCreationKey_ = nil;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefFrame> editingFrame_;
  NSString *editingRequestID_ = nil;
  uint64_t assistanceGeneration_ = 0;
  uint64_t resourceRevision_ = 0, lastSafeRevision_ = 0;
  NSString *lastSafeToken_ = nil;
  bool hasMediaAccess_ = false, webAudioInspectionReady_ = false;
  bool awaitingCreation_ = true;
  int webAudioEnableID_ = 0;
  std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> activeDownloads_;
  std::map<std::string, std::string> audioContexts_;
  CefRefPtr<CefRegistration> registration_;
  int nextEvaluation_ = 0;
  std::map<int, bool> clipRequests_;
  std::set<int> visualRequests_;
  std::map<int, void (^)(id, NSError *)> evaluations_;
  IMPLEMENT_REFCOUNTING(BrowserClient);
};

int gAsyncShutdownStage = 0;
NSDate *gAsyncShutdownDeadline = nil;
NSMutableArray *gAsyncShutdownCallbacks = nil;
ProfileFlushState gAsyncShutdownFlush;

void CompleteAsyncShutdown(BOOL clean) {
  NSArray *callbacks = [gAsyncShutdownCallbacks copy];
  gAsyncShutdownCallbacks = nil;
  gAsyncShutdownStage = 0;
  gAsyncShutdownFlush = {};
  gAsyncShutdownDeadline = nil;
  gShuttingDown = false;
  if (!clean && gStarted) {
    // A failed pre-close flush leaves browsing intact. A close timeout may
    // already have closed views; keep CEF pumping so remaining closes finish
    // and the app can still show an error, retry or open a new window.
    gFallbackTimer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
      if (gStarted && !gShuttingDown) PumpChromiumWork();
    }];
    [[NSRunLoop mainRunLoop] addTimer:gFallbackTimer forMode:NSRunLoopCommonModes];
  }
  for (void (^callback)(BOOL) in callbacks) callback(clean);
}
void ScheduleAsyncShutdownStep();
void AsyncShutdownStep() {
  if (!gAsyncShutdownStage) return;
  @autoreleasepool { PumpChromiumWork(); }
  if (gAsyncShutdownStage == 1 || gAsyncShutdownStage == 3) {
    if (gAsyncShutdownFlush.pending->load() == 0) {
      if (IsEngineSmoke()) fprintf(stderr,"Synthetic async cookie flush: contexts=%zu unavailable=%zu pending=0\n",gAsyncShutdownFlush.contexts,gAsyncShutdownFlush.unavailable);
      if (gAsyncShutdownFlush.unavailable) { CompleteAsyncShutdown(NO); return; }
      if (gAsyncShutdownStage == 1) {
        for (NCChromiumView *view in gViews.allObjects) [view close];
        CloseAuxiliaryBrowsers();
        gAsyncShutdownStage = 2;
        gAsyncShutdownDeadline = [NSDate dateWithTimeIntervalSinceNow:5];
      } else {
        gProfileContexts.clear();
        gPendingPopupViews = nil;
        gAsyncShutdownStage = 4;
        gAsyncShutdownDeadline = [NSDate dateWithTimeIntervalSinceNow:0.1];
      }
    } else if (gAsyncShutdownDeadline.timeIntervalSinceNow <= 0) { CompleteAsyncShutdown(NO); return; }
  } else if (gAsyncShutdownStage == 2) {
    if (gBrowserCount == 0 && gPendingBrowserCount == 0) {
      gAsyncShutdownFlush = BeginPersistentProfileCookieFlush();
      gAsyncShutdownStage = 3;
      gAsyncShutdownDeadline = [NSDate dateWithTimeIntervalSinceNow:2];
    } else if (gAsyncShutdownDeadline.timeIntervalSinceNow <= 0) {
      if (IsEngineSmoke()) fprintf(stderr,"Synthetic async close timeout: live=%d pending=%d\n",gBrowserCount,gPendingBrowserCount);
      CompleteAsyncShutdown(NO); return;
    }
  } else if (gAsyncShutdownStage == 4 && gAsyncShutdownDeadline.timeIntervalSinceNow <= 0) {
    CefShutdown();
    gStarted = false; gApp = nullptr; gLoader.reset(); gRootCachePath = nil;
    CompleteAsyncShutdown(YES); return;
  }
  ScheduleAsyncShutdownStep();
}
void ScheduleAsyncShutdownStep() {
  // Let the originating CEF/AppKit callback unwind. Nested synchronous pumps
  // cannot reliably destroy the currently active native browser view.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ AsyncShutdownStep(); });
}
}

@interface NCApplication () <CefAppProtocol>
@property(nonatomic) BOOL handlingSendEvent;
@property(nonatomic) BOOL deferredTermination;
@property(nonatomic, strong) id deferredTerminationSender;
@end
@implementation NCApplication
- (BOOL)isHandlingSendEvent { return _handlingSendEvent; }
- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent scoper;
  [super sendEvent:event];
}
- (void)terminate:(id)sender {
  if (_deferredTermination) return;
  if (gMessagePumpDepth > 0 || _handlingSendEvent) {
    // CEF may route Cmd-Q while its external pump is running inside a serial
    // main-dispatch callback. terminateLater's nested AppKit loop would then
    // starve the async shutdown blocks queued behind that same callback. Do
    // not enter that loop or unload CEF until its native callback has returned.
    _deferredTermination = YES;
    _deferredTerminationSender = sender;
    [[NSRunLoop mainRunLoop] performInModes:@[NSDefaultRunLoopMode, NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode] block:^{ [self finishDeferredTermination]; }];
    return;
  }
  [super terminate:sender];
}
- (void)finishDeferredTermination {
  if (gMessagePumpDepth > 0 || _handlingSendEvent) {
    // A native file/menu panel may still have a nested loop. Retry with a
    // bounded timer rather than recursively scheduling immediate run-loop work.
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.01 repeats:NO block:^(NSTimer *) { [self finishDeferredTermination]; }];
    for (NSString *mode in @[NSDefaultRunLoopMode, NSModalPanelRunLoopMode, NSEventTrackingRunLoopMode]) [[NSRunLoop mainRunLoop] addTimer:timer forMode:mode];
    return;
  }
  id sender = _deferredTerminationSender;
  _deferredTerminationSender = nil;
  _deferredTermination = NO;
  [super terminate:sender];
}
@end

@implementation NCChromiumRuntime
+ (void)configureMeshPort:(uint16_t)port { if (!gStarted) gMeshPort = port; }
+ (BOOL)start {
  NSAssert([NSThread isMainThread], @"Chromium must initialize on the main thread.");
  if (gStarted) return YES;
  gShuttingDown = false;
  gLoader = std::make_unique<CefScopedLibraryLoader>();
  if (!gLoader->LoadInMain()) { gLoader.reset(); return NO; }
  if (![NSApp conformsToProtocol:@protocol(CefAppProtocol)]) {
    NSLog(@"Chromium requires NCApplication to be created before SwiftUI starts.");
    return NO;
  }
  NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
  std::vector<std::string> storage;
  for (NSString *arg in arguments) storage.push_back(arg.UTF8String);
  std::vector<char *> argv;
  for (std::string& arg : storage) argv.push_back(arg.data());
  CefMainArgs mainArgs((int)argv.size(), argv.data());
  CefSettings settings;
  if (gMeshPort) settings.command_line_args_disabled = true;
  settings.external_message_pump = true;
#ifdef ATLAS_CHROMIUM_HOST
  settings.windowless_rendering_enabled = true;
  // Keep the framework and all sandboxed CEF helpers inside this XPC
  // service bundle. CEF must use the service as its main bundle as well.
  NSString *hostBundle = NSBundle.mainBundle.bundlePath;
  if (!StartShields()) {
    NSLog(@"Unable to load the bundled MEN filters.");
    gLoader.reset();
    return NO;
  }
  CefString(&settings.main_bundle_path) = CS(hostBundle);
  CefString(&settings.framework_dir_path) = CS([hostBundle stringByAppendingPathComponent:@"Contents/Frameworks/Chromium Embedded Framework.framework"]);
#endif
  settings.no_sandbox = false;
  settings.persist_session_cookies = true;
  // Never request another Chromium application's Safe Storage key.
  settings.log_severity = LOGSEVERITY_WARNING;
#if defined(ATLAS_CHROMIUM_HOST) && defined(ATLAS_ISOLATION_TEST)
  // A signed test run ID is mandatory for every disposable service root.
  CefString(&settings.keychain_service_name) = "Atlas Fixture Safe Storage";
  CefString(&settings.keychain_account_name) = "Atlas Fixture";
  NSString *run = [NSBundle.mainBundle objectForInfoDictionaryKey:@"AtlasTestRun"];
  if (!ATIdentifier(run)) return NO;
#if defined(ATLAS_CIRCUIT_PROBE)
  NSNumber *port = [NSBundle.mainBundle objectForInfoDictionaryKey:@"AtlasTestCircuitSOCKSPort"];
  if (![NSBundle.mainBundle.bundleIdentifier hasPrefix:@"test.local.atlas.isolated."] ||
      ![port isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)port) != CFNumberGetTypeID() ||
      CFNumberIsFloatType((__bridge CFNumberRef)port) || port.longLongValue < 1024 ||
      port.longLongValue > 65535) return NO;
  gCircuitPort = port.intValue;
  settings.command_line_args_disabled = true;
#endif
  NSString *support = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"atlas-test-" stringByAppendingString:run]];
#else
  // Keep the identifiers from the original in-process browser, including the
  // historical folder name. Moving the engine must never create a new profile.
  CefString(&settings.keychain_service_name) = "Native Atlas Safe Storage";
  CefString(&settings.keychain_account_name) = "Native Atlas";
#ifdef ATLAS_CHROMIUM_HOST
  if (![NSBundle.mainBundle.bundleIdentifier isEqual:@"com.ziz.native-atlas.host"]) return NO;
  NSString *support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"NativeChrome/Chromium"];
#else
  NSString *support = NSProcessInfo.processInfo.environment[@"NATIVE_CHROME_USER_DATA_DIR"];
  if (!support.length) support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"NativeChrome/Chromium"];
#endif
#endif
  [[NSFileManager defaultManager] createDirectoryAtPath:support withIntermediateDirectories:YES attributes:nil error:nil];
  char canonicalPath[PATH_MAX];
  if (realpath(support.fileSystemRepresentation, canonicalPath)) support = [NSString stringWithUTF8String:canonicalPath];
  CefString(&settings.root_cache_path) = CS(support);
  CefString(&settings.cache_path) = CS([support stringByAppendingPathComponent:@"Default"]);
  CefString(&settings.log_file) = CS([support stringByAppendingPathComponent:@"engine.log"]);
  CefString(&settings.locale) = "en-US";
  NSString *helper = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Frameworks/Meridian Helper.app/Contents/MacOS/Meridian Helper"];
  // Retain compatibility with disposable bundles staged before the display rename.
  if (![[NSFileManager defaultManager] isExecutableFileAtPath:helper])
    helper = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Frameworks/ctOS Helper.app/Contents/MacOS/ctOS Helper"];
  CefString(&settings.browser_subprocess_path) = CS(helper);
  gApp = new RuntimeApp();
  gStarted = CefInitialize(mainArgs, settings, gApp, nullptr);
  if (!gStarted) { gApp = nullptr; gLoader.reset(); return NO; }
  gRootCachePath = support;
  gViews = [NSHashTable weakObjectsHashTable];
  gPendingPopupViews = [NSMutableDictionary dictionary];
  gFallbackTimer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
    if (gStarted && !gShuttingDown) PumpChromiumWork();
  }];
  [[NSRunLoop mainRunLoop] addTimer:gFallbackTimer forMode:NSRunLoopCommonModes];
  return YES;
}
+ (BOOL)isStarted { return gStarted; }
+ (NSInteger)liveBrowserCount { return gBrowserCount; }
+ (BOOL)openExtensionsWithProfileIdentifier:(NSString *)profileIdentifier {
  NSAssert(NSThread.isMainThread, @"Chromium extension management must run on the main thread.");
  if (gShuttingDown || !IsEngineSmoke()) return NO;
  NSUUID *uuid = profileIdentifier.length ? [[NSUUID alloc] initWithUUIDString:profileIdentifier] : nil;
  if (profileIdentifier.length && !uuid) return NO;
  NSString *canonical = uuid ? uuid.UUIDString.lowercaseString : @"";
  if (![self start]) return NO;
  const std::string key = canonical.UTF8String;
  auto existing = gExtensionManagerProfiles.find(key);
  if (existing != gExtensionManagerProfiles.end()) {
    auto browser = gAuxiliaryBrowsers.find(existing->second);
    if (browser != gAuxiliaryBrowsers.end()) { FocusAuxiliaryBrowser(browser->second); return YES; }
    gExtensionManagerProfiles.erase(existing);
  }
  if (gPendingExtensionManagerProfiles.contains(key)) return YES;
  NSError *error = nil;
  auto context = ProfileContext(canonical, NO, &error);
  if (!context) return NO;
  // macOS forces parent_view hosts to Alloy style, whose internal extension
  // page is unavailable. A Chrome-style window provides the real manager while
  // sharing only this selected normal profile's request context.
  CefWindowInfo info;
  info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
  info.bounds = CefRect(140, 120, 980, 720);
  CefString(&info.window_name) = "Meridian Extensions";
  CefBrowserSettings settings;
  CefRefPtr<ExtensionManagerClient> client = new ExtensionManagerClient(key);
  if (!CefBrowserHost::CreateBrowser(info, client, "chrome://extensions/", settings, nullptr, context)) {
    client->creationFailed(); return NO;
  }
  return YES;
}
+ (NSString *)engineVersion { return [NSString stringWithFormat:@"Chromium %s · CEF %s", MAKE_STRING(CHROME_VERSION_MAJOR) "." MAKE_STRING(CHROME_VERSION_MINOR) "." MAKE_STRING(CHROME_VERSION_BUILD) "." MAKE_STRING(CHROME_VERSION_PATCH), CEF_VERSION]; }
+ (void)shutdownWithCompletion:(void (^)(BOOL))completion {
  if (!gStarted) { dispatch_async(dispatch_get_main_queue(), ^{ completion(YES); }); return; }
  if (gShuttingDown) {
    if (gAsyncShutdownStage) [gAsyncShutdownCallbacks addObject:[completion copy]];
    else dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
    return;
  }
  gShuttingDown = true;
  [gFallbackTimer invalidate]; gFallbackTimer = nil;
  gAsyncShutdownCallbacks = [NSMutableArray arrayWithObject:[completion copy]];
  gAsyncShutdownFlush = BeginPersistentProfileCookieFlush();
  gAsyncShutdownDeadline = [NSDate dateWithTimeIntervalSinceNow:2];
  gAsyncShutdownStage = 1;
  ScheduleAsyncShutdownStep();
}
+ (void)shutdown {
  if (IsEngineSmoke()) fprintf(stderr,"Synthetic shutdown entry: started=%d closing=%d live=%d pending=%d\n",gStarted,gShuttingDown,gBrowserCount,gPendingBrowserCount);
  if (!gStarted || gShuttingDown) return;
  gShuttingDown = true;
  [gFallbackTimer invalidate];
  gFallbackTimer = nil;
  for (NCChromiumView *view in gViews.allObjects) [view close];
  CloseAuxiliaryBrowsers();
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
  while ((gBrowserCount > 0 || gPendingBrowserCount > 0) && deadline.timeIntervalSinceNow > 0) {
    @autoreleasepool {
      PumpChromiumWork();
      [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
  }
  if (IsEngineSmoke()) fprintf(stderr,"Synthetic shutdown closed: live=%d pending=%d\n",gBrowserCount,gPendingBrowserCount);
  if (gBrowserCount == 0 && gPendingBrowserCount == 0) {
    FlushPersistentProfileCookies();
    gProfileContexts.clear();
    gPendingPopupViews = nil;
    // Releasing custom contexts schedules browser-context destruction. Let its
    // storage shutdown tasks run before unloading Chromium's process runtime.
    NSDate *storageDeadline = [NSDate dateWithTimeIntervalSinceNow:0.1];
    do {
      @autoreleasepool {
        PumpChromiumWork();
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
      }
    } while (storageDeadline.timeIntervalSinceNow > 0);
    CefShutdown();
    gStarted = false;
    gApp = nullptr;
    gLoader.reset();
    gRootCachePath = nil;
  }
}
@end

@implementation NCChromiumView
- (instancetype)initWithFrame:(NSRect)frame { return [self initWithFrame:frame privateBrowsing:NO]; }
- (instancetype)initWithFrame:(NSRect)frame privateBrowsing:(BOOL)privateBrowsing {
  return [self initWithFrame:frame privateBrowsing:privateBrowsing profileIdentifier:@""];
}
- (instancetype)initWithFrame:(NSRect)frame privateBrowsing:(BOOL)privateBrowsing profileIdentifier:(NSString *)profileIdentifier {
  self = [super initWithFrame:frame];
  if (self) {
    _privateBrowsing = privateBrowsing;
    NSUUID *identifier = profileIdentifier.length ? [[NSUUID alloc] initWithUUIDString:profileIdentifier] : nil;
    _profileConfigurationValid = !profileIdentifier.length || identifier != nil;
    _profileIdentifier = identifier ? identifier.UUIDString.lowercaseString : [profileIdentifier copy];
    _pageURL = @"";
    _pageTitle = @"New tab";
    _assistanceRequestKind = @"ask";
    _pendingURL = @"about:blank";
    self.wantsLayer = YES;
    self.layer.backgroundColor = NSColor.textBackgroundColor.CGColor;
  }
  return self;
}
- (BOOL)isFlipped { return YES; }
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
#ifdef ATLAS_CHROMIUM_HOST
  // The XPC service owns windowless browsers, attached explicitly by the host.
}
- (void)atStartBrowser {
  if (!self.atViewport || _creating || _browserReady || _closed) return;
#else
  if (!self.window || _creating || _browserReady || _closed) return;
#endif
  if (!_profileConfigurationValid) { [self notifyError:@"This browser profile has an invalid identifier. No website storage was opened."]; return; }
  if (![NCChromiumRuntime start]) { [self notifyError:@"Chromium could not start. Rebuild the app to restore its runtime."]; return; }
  NSError *contextError = nil;
  auto context = ProfileContext(_profileIdentifier, _privateBrowsing, &contextError);
  if (!context) { [self notifyError:@"Chromium could not open this profile's website storage. Existing data has been preserved."]; return; }
  _creating = YES;
  [gViews addObject:self];
  _client = new BrowserClient(self);
  CefWindowInfo info;
#ifdef ATLAS_CHROMIUM_HOST
  info.SetAsWindowless(nullptr);
  info.shared_texture_enabled = self.atViewport.accelerated;
#else
  info.SetAsChild((__bridge void *)self, CefRect(0, 0, std::max(1, (int)self.bounds.size.width), std::max(1, (int)self.bounds.size.height)));
#endif
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  settings.background_color = CefColorSetARGB(255, 255, 255, 255);
#ifdef ATLAS_CHROMIUM_HOST
  settings.windowless_frame_rate = self.atViewport.frameRate;
#endif
  if (!CefBrowserHost::CreateBrowser(info, _client, CS(_pendingURL), settings, nullptr, context)) {
    _creating = NO;
    _client->creationFailed();
    [self notifyError:@"Chromium could not create this tab."];
  }
}
- (NSString *)profileCachePath {
  return _client && _client->browser() ? NS(_client->browser()->GetHost()->GetRequestContext()->GetCachePath()) : @"";
}
- (NSDictionary<NSString *, id> *)siteSecurityInfo {
  NSMutableDictionary<NSString *, id> *result = [@{@"url": self.pageURL ?: @"", @"status": @"unknown", @"hasCertificate": @NO, @"certificateValid": @NO} mutableCopy];
  if (_closed || !_client || !_client->browser()) return result;
#ifdef ATLAS_CHROMIUM_HOST
  if (gShields) result[@"shieldBlocked"] = @(_client->shieldCount());
#endif
  auto entry = _client->browser()->GetHost()->GetVisibleNavigationEntry();
  if (!entry) return result;
  NSString *url = NS(entry->GetURL());
  result[@"url"] = url;
  NSString *scheme = [NSURLComponents componentsWithString:url].scheme.lowercaseString;
  if ([scheme isEqualToString:@"http"]) { result[@"status"] = @"insecure"; return result; }
  if (![scheme isEqualToString:@"https"]) return result;
  auto ssl = entry->GetSSLStatus();
  if (!ssl) return result;
  auto certificate = ssl->GetX509Certificate();
  unsigned int status = ssl->GetCertStatus();
  unsigned int content = ssl->GetContentStatus();
  // EV/revocation-checking/SHA1-presence are informational status flags. All
  // other flags, including an unknown future verification flag, fail closed.
  constexpr unsigned int informational = CERT_STATUS_IS_EV | CERT_STATUS_REV_CHECKING_ENABLED | CERT_STATUS_SHA1_SIGNATURE_PRESENT;
  BOOL valid = certificate && ssl->IsSecureConnection() && (status & ~informational) == 0;
  result[@"certStatus"] = @(status);
  result[@"contentStatus"] = @(content);
  result[@"hasCertificate"] = @(certificate != nullptr);
  result[@"certificateValid"] = @(valid);
  if (certificate) {
    result[@"status"] = valid && content == SSL_CONTENT_NORMAL_CONTENT ? @"secure" : @"insecure";
    auto subject = certificate->GetSubject();
    auto issuer = certificate->GetIssuer();
    if (subject) result[@"subject"] = NS(subject->GetDisplayName());
    if (issuer) result[@"issuer"] = NS(issuer->GetDisplayName());
    if (NSDate *date = CertificateDate(certificate->GetValidStart())) result[@"validFrom"] = date;
    if (NSDate *date = CertificateDate(certificate->GetValidExpiry())) result[@"validTo"] = date;
  }
  return result;
}
- (BOOL)openWebsiteAuthenticationWindow {
  if (!NSThread.isMainThread || !gStarted || gShuttingDown || _closed || _privateBrowsing ||
      _creating || _resourceSleepClosing || !self.browserReady || !_client ||
#ifdef ATLAS_CHROMIUM_HOST
      !self.atViewport || self.atViewport.hidden) {
#else
      !self.window.isVisible || self.window.isMiniaturized || self.isHiddenOrHasHiddenAncestor ||
      NSIsEmptyRect(self.visibleRect)) {
#endif
    return NO;
  }
  auto browser = _client->browser();
  if (!browser || !browser->IsValid() || browser->IsLoading() ||
      gWebsiteAuthenticationSources.contains(browser->GetIdentifier())) {
    return NO;
  }
  auto host = browser->GetHost();
  auto entry = host->GetVisibleNavigationEntry();
  auto frame = browser->GetMainFrame();
  if (!entry || !entry->IsValid() || !entry->GetCompletionTime().val || entry->HasPostData() ||
      !frame || !frame->IsValid() || entry->GetURL() != frame->GetURL() ||
      entry->GetURL() != CS(self.pageURL)) {
    return NO;
  }
  const CefString url = entry->GetURL();
  const auto origin = SafeHttpsOrigin(url);
  if (origin.empty() || ![self.siteSecurityInfo[@"status"] isEqualToString:@"secure"]) return NO;
  auto context = host->GetRequestContext();
  if (!context) return NO;

  CefRefPtr<WebsiteAuthenticationClient> client =
      new WebsiteAuthenticationClient(browser->GetIdentifier(), url, origin, context);
  CefWindowInfo window;
  window.runtime_style = CEF_RUNTIME_STYLE_CHROME;
  window.bounds = CefRect(140, 120, 900, 700);
  CefString(&window.window_name) = CS([@"Website sign-in · " stringByAppendingString:NS(origin)]);
  CefBrowserSettings settings;
  settings.javascript_access_clipboard = STATE_DISABLED;
  settings.javascript_dom_paste = STATE_DISABLED;
  if (!CefBrowserHost::CreateBrowser(window, client, "about:blank", settings, nullptr, context)) {
    client->creationFailed();
    return NO;
  }
  return YES;
}
- (void)getSiteCookieCount:(void (^)(NSInteger, NSError *))completion {
  if (_closed || !_client || !_client->browser()) { completion(0, EngineError(@"This page is not ready.")); return; }
  auto entry = _client->browser()->GetHost()->GetVisibleNavigationEntry();
  NSString *url = entry ? NS(entry->GetURL()) : @"";
  NSURLComponents *components = [NSURLComponents componentsWithString:url];
  if (!components.host.length || ![@[@"http", @"https"] containsObject:components.scheme.lowercaseString]) {
    completion(0, EngineError(@"Cookies are available for loaded websites only.")); return;
  }
  auto manager = _client->browser()->GetHost()->GetRequestContext()->GetCookieManager(nullptr);
  if (!manager) { completion(0, EngineError(@"Cookies for this page could not be read.")); return; }
  CefRefPtr<SiteCookieCountVisitor> visitor = new SiteCookieCountVisitor(completion);
  if (!manager->VisitUrlCookies(CS(url), true, visitor)) visitor->failed();
}
- (BOOL)openExtensionsManager {
  if (_privateBrowsing || _closed || _resourceSleepClosing) return NO;
  return [NCChromiumRuntime openExtensionsWithProfileIdentifier:_profileIdentifier];
}
- (BOOL)canAttachPopup { return !_closed && !_resourceSleepClosing && [self.delegate respondsToSelector:@selector(chromiumView:didCreatePopup:)]; }
- (void)attachPopup:(NCChromiumView *)popup { [self.delegate chromiumView:self didCreatePopup:popup]; }
- (CefRefPtr<BrowserClient>)prepareForPopup:(NSString *)key {
  _creating = YES;
  _isPopup = YES;
  [gViews addObject:self];
  _client = new BrowserClient(self);
  _client->setPopupCreationKey(key);
  return _client;
}
- (void)popupCreationAborted {
  _creating = NO;
  if (_client) _client->creationFailed();
  if ([self.delegate respondsToSelector:@selector(chromiumView:didFailLoad:)]) [self.delegate chromiumView:self didFailLoad:@"The website's popup could not be opened."];
  if ([self.delegate respondsToSelector:@selector(chromiumViewDidClosePopup:)]) [self.delegate chromiumViewDidClosePopup:self];
  [gViews removeObject:self];
  [self close];
}
- (void)layout {
  [super layout];
#ifdef ATLAS_CHROMIUM_HOST
  if (self.atViewport) return;
#endif
  if (_client && _client->browser()) {
    NSView *child = (__bridge NSView *)_client->browser()->GetHost()->GetWindowHandle();
    child.frame = self.bounds;
    child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  }
}
- (void)browserCreated {
  _creating = NO;
  if (_closed) { _client->retainOwnerForClose(self); CloseCancelledBrowser::post(_client->browser()); return; }
  self.browserReady = YES;
#ifdef ATLAS_CHROMIUM_HOST
  if (_deferredNavigation) { _client->browser()->GetMainFrame()->LoadURL(CS(_deferredNavigation)); _deferredNavigation = nil; }
#endif
  _client->browser()->GetHost()->SetAudioMuted(_audioMuted);
  if (_zoomLevel != 0) _client->browser()->GetHost()->SetZoomLevel(_zoomLevel);
  [self setNeedsLayout:YES];
  [self notifyState];
  // First navigation can be ready while the external pump is still scheduled
  // for an idle deadline. Request one coalesced turn after OnAfterCreated
  // returns so the compositor can present without waiting for that deadline.
  if (gApp && !gShuttingDown) gApp->OnScheduleMessagePumpWork(0);
}
- (void)browserClosed {
  BOOL spontaneousPopupClose = _isPopup && !_closed && !_resourceSleepClosing;
  self.browserReady = NO; _creating = NO; _closed = YES; _resourceSleepClosing = NO;
  _resourceSleepEligibility = nil;
  [gViews removeObject:self];
  if (_resourceSleepCompletion) { auto completion = _resourceSleepCompletion; _resourceSleepCompletion = nil; completion(YES); }
  if (spontaneousPopupClose && [self.delegate respondsToSelector:@selector(chromiumViewDidClosePopup:)]) [self.delegate chromiumViewDidClosePopup:self];
}
- (void)notifyState {
  __weak NCChromiumView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    NCChromiumView *strongSelf = weakSelf;
    if (strongSelf && !strongSelf->_closed && [strongSelf.delegate respondsToSelector:@selector(chromiumViewDidUpdateState:)]) [strongSelf.delegate chromiumViewDidUpdateState:strongSelf];
  });
}
- (void)notifyURL:(NSString *)url { self.pageURL = url; [self notifyState]; }
- (void)notifyTitle:(NSString *)title { self.pageTitle = title.length ? title : self.pageURL; [self notifyState]; }
- (void)notifyLoading:(BOOL)loading back:(BOOL)back forward:(BOOL)forward {
  self.isLoading = loading; self.canGoBack = back; self.canGoForward = forward;
  if (!loading) self.estimatedProgress = 1;
  [self notifyState];
}
- (void)notifyProgress:(double)progress { self.estimatedProgress = progress; [self notifyState]; }
- (void)notifyError:(NSString *)error {
  __weak NCChromiumView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    NCChromiumView *view = weakSelf;
    if (view && !view->_closed && [view.delegate respondsToSelector:@selector(chromiumView:didFailLoad:)]) [view.delegate chromiumView:view didFailLoad:error];
  });
}
- (void)notifyNewTab:(NSString *)url {
  __weak NCChromiumView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    NCChromiumView *view = weakSelf;
    if (view && !view->_closed && [view.delegate respondsToSelector:@selector(chromiumView:didRequestNewTab:)]) [view.delegate chromiumView:view didRequestNewTab:url];
  });
}
- (void)notifyDownload:(NSDictionary *)download {
  __weak NCChromiumView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    NCChromiumView *view = weakSelf;
    if (view && !view->_closed && [view.delegate respondsToSelector:@selector(chromiumView:didUpdateDownload:)]) [view.delegate chromiumView:view didUpdateDownload:download];
  });
}
- (void)notifyMatches:(NSInteger)count active:(NSInteger)active {
  if (!_closed && [self.delegate respondsToSelector:@selector(chromiumView:didFindMatches:activeMatch:)]) [self.delegate chromiumView:self didFindMatches:count activeMatch:active];
}
- (void)notifyAssistance:(NSString *)text editable:(BOOL)editable kind:(NSString *)kind {
  __weak NCChromiumView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    NCChromiumView *view = weakSelf;
    if (!view || view->_closed) return;
    view.assistanceRequestKind = kind;
    if ([view.delegate respondsToSelector:@selector(chromiumView:didRequestAssistance:editable:)])
      [view.delegate chromiumView:view didRequestAssistance:text editable:editable];
  });
}
- (void)replaceSelection:(NSString *)text { if (_client) _client->replaceSelection(text); }
- (void)loadURL:(NSString *)url {
  _pendingURL = [url copy];
  self.pageURL = url;
#ifdef ATLAS_CHROMIUM_HOST
  if (_client && _client->browser()) _client->browser()->GetMainFrame()->LoadURL(CS(url));
  else if (_creating) _deferredNavigation = [url copy];
#else
  if (_client && _client->browser()) _client->browser()->GetMainFrame()->LoadURL(CS(url));
#endif
}
- (void)goBack { if (_client && _client->browser()) _client->browser()->GoBack(); }
- (void)goForward { if (_client && _client->browser()) _client->browser()->GoForward(); }
- (void)reload { if (_client && _client->browser()) _client->browser()->Reload(); }
- (void)stop { if (_client && _client->browser()) _client->browser()->StopLoad(); }
- (BOOL)cancelDownload:(NSInteger)identifier { return !_closed && _client && _client->controlDownload(identifier, &CefDownloadItemCallback::Cancel); }
- (BOOL)pauseDownload:(NSInteger)identifier { return !_closed && _client && _client->controlDownload(identifier, &CefDownloadItemCallback::Pause); }
- (BOOL)resumeDownload:(NSInteger)identifier { return !_closed && _client && _client->controlDownload(identifier, &CefDownloadItemCallback::Resume); }
- (double)zoomLevel { return _zoomLevel; }
- (void)setZoomLevel:(double)zoomLevel { _zoomLevel = zoomLevel; if (_client && _client->browser()) _client->browser()->GetHost()->SetZoomLevel(zoomLevel); }
- (BOOL)audioMuted { return !_closed && _client && _client->browser() ? _client->browser()->GetHost()->IsAudioMuted() : _audioMuted; }
- (void)setAudioMuted:(BOOL)muted { _audioMuted = muted; if (!_closed && _client && _client->browser()) _client->browser()->GetHost()->SetAudioMuted(muted); }
- (void)find:(NSString *)text forward:(BOOL)forward { if (_client && _client->browser()) _client->browser()->GetHost()->Find(CS(text), forward, false, true); }
- (void)stopFinding { if (_client && _client->browser()) _client->browser()->GetHost()->StopFinding(true); }
- (void)focusPage {
#ifdef ATLAS_CHROMIUM_HOST
  if (self.atViewport.hidden) return;
  self.atViewport.focused = YES;
#endif
  if (_client && _client->browser()) _client->browser()->GetHost()->SetFocus(true);
}
- (void)getPageText:(void (^)(NSString *))completion {
  if (_client && _client->browser()) _client->browser()->GetMainFrame()->GetText(new TextVisitor(completion));
  else completion(@"");
}
- (void)captureClipImage:(void (^)(NSData *, NSError *))completion {
  if (_client) _client->evaluate(@"", ^(id image, NSError *error) { completion(image, error); }, true);
  else completion(nil, EngineError(@"The page is not ready."));
}
- (void)captureVisualImage:(void (^)(NSData *, NSError *))completion {
  NSError *blocked = EngineError(@"This page cannot be shared visually.");
#ifdef ATLAS_CHROMIUM_HOST
  NSString *document = self.atViewport.documentID, *address = self.pageURL;
  NSURL *url = [NSURL URLWithString:address];
  if (!document.length || !url.host.length || url.user || url.password ||
      ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) { completion(nil, blocked); return; }
  CefRefPtr<BrowserClient> client = _client;
  BOOL (^current)(void) = ^BOOL{
    if (!client || self->_client != client || self->_closed || self->_privateBrowsing ||
        !self.browserReady || self.resourceSleepClosing || self.atViewport.hidden ||
        ![self.atViewport.documentID isEqual:document] || ![self.pageURL isEqual:address]) return NO;
    auto browser = client->browser();
    if (!browser || !browser->IsValid() || browser->IsLoading()) return NO;
    auto entry = browser->GetHost()->GetVisibleNavigationEntry();
    auto frame = browser->GetMainFrame();
    return entry && entry->IsValid() && !entry->HasPostData() && frame && frame->IsValid() &&
           entry->GetURL() == frame->GetURL() && frame->GetURL() == CS(address);
  };
  if (!current()) { completion(nil, blocked); return; }
  client->visualContext(^(int context) {
    if (!context || !current()) { completion(nil, blocked); return; }
    client->visualAllowed(context, ^(BOOL safe) {
      if (!safe || !current()) { completion(nil, blocked); return; }
      [self captureClipImage:^(NSData *bytes, NSError *error) {
        if (error || !bytes.length || !current()) { completion(nil, blocked); return; }
        client->visualAllowed(context, ^(BOOL stillSafe) {
          if (stillSafe && current()) completion(bytes, nil);
          else completion(nil, blocked);
        });
      }];
    });
  });
#else
  completion(nil, blocked);
#endif
}
- (void)executeJavaScript:(NSString *)script {
  if (_client && _client->browser()) _client->browser()->GetMainFrame()->ExecuteJavaScript(CS(script), _client->browser()->GetMainFrame()->GetURL(), 0);
}
- (void)evaluateJavaScript:(NSString *)expression completion:(void (^)(id, NSError *))completion {
  if (_client) _client->evaluate(expression, completion);
  else completion(nil, EngineError(@"The page is not ready."));
}
- (void)inspectResourceSafety:(void (^)(NSDictionary<NSString *, id> *, NSError * _Nullable))completion {
  if (!_closed && _client && _client->browser()) _client->inspectResources(completion);
  else completion(@{}, EngineError(@"The page is not ready."));
}
- (BOOL)isClosingForResourceSleep { return _resourceSleepClosing && _resourceSleepCompletion != nil; }
- (BOOL)resourceSleepClosing { return [self isClosingForResourceSleep]; }
- (void)resourceSleepRefused {
  _resourceSleepClosing = NO; ++_resourceSleepGeneration;
  _resourceSleepEligibility = nil;
  if (_resourceSleepCompletion) { auto completion = _resourceSleepCompletion; _resourceSleepCompletion = nil; completion(NO); }
}
- (void)cancelResourceSleep {
  // Once Chromium has entered its native close sequence it cannot be rolled
  // back. Keep the completion until the actual close acknowledgement arrives.
  if (!_resourceSleepClosing) [self resourceSleepRefused];
}
- (void)requestResourceSleep:(NSString *)token completion:(void (^)(BOOL))completion {
  [self requestResourceSleep:token ifStillEligible:^{ return YES; } completion:completion];
}
- (void)requestResourceSleep:(NSString *)token ifStillEligible:(BOOL (^)(void))eligibility completion:(void (^)(BOOL))completion {
  if (_closed || _resourceSleepCompletion || !_client || !_client->validResourceToken(token)) { completion(NO); return; }
  _resourceSleepCompletion = [completion copy];
  _resourceSleepEligibility = [eligibility copy];
  const uint64_t generation = ++_resourceSleepGeneration;
  __weak NCChromiumView *weakSelf = self;
  _client->inspectResources(^(NSDictionary *snapshot, NSError *error) {
    NCChromiumView *view = weakSelf;
    if (!view || view->_closed || view->_resourceSleepGeneration != generation) return;
    NSString *freshToken = snapshot[@"token"];
    if (error || !view->_client || !view->_client->validResourceToken(freshToken)
        || !view->_resourceSleepEligibility || !view->_resourceSleepEligibility()) { [view resourceSleepRefused]; return; }
    view->_resourceSleepClosing = YES;
    view->_client->retainOwnerForClose(view);
    view->_client->browser()->GetHost()->CloseBrowser(false);
  });
}
- (void)showDeveloperTools {
  if (!_client || !_client->browser()) return;
  CefWindowInfo info; info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  _client->browser()->GetHost()->ShowDevTools(info, nullptr, settings, CefPoint());
}
- (void)printPage { if (_client && _client->browser()) _client->browser()->GetHost()->Print(); }
#ifdef ATLAS_CHROMIUM_HOST
#include "../ChromiumIsolation/HostInput.inc"
#endif
- (void)close {
  if (_closed) return;
  _closed = YES;
#ifdef ATLAS_CHROMIUM_HOST
  if (_client) _client->atCancel();
#endif
  if (!_resourceSleepClosing) [self resourceSleepRefused];
  if (_client && (_client->browser() || _creating)) _client->retainOwnerForClose(self);
  if (_client && _client->browser()) _client->browser()->GetHost()->CloseBrowser(true);
  [gViews removeObject:self];
}
- (void)dealloc {
  if (_client) {
    _client->detach();
    if (_client->browser()) _client->browser()->GetHost()->CloseBrowser(true);
  }
}
@end

// Embedded Alloy tabs cannot host chrome://extensions on macOS. The native
// Atlas page owns a separate non-navigable controller for Chromium's manager.
// Its sole output is a small snapshot. Page scripts, history and assistant
// tools never receive either the controller or a generic evaluation interface.
namespace {
class AtlasExtensionsClient;
constexpr char kExtensionsURL[] = "chrome://extensions/";
NSString *const kExtensionsUnavailable = @"Meridian couldn't open extensions for this profile.";
}
@interface NCExtensionsView () {
  CefRefPtr<AtlasExtensionsClient> _manager;
  NSString *_identifier;
  BOOL _starting;
  NSUInteger _generation;
}
- (void)startManager:(NSUInteger)generation;
- (void)receiveSnapshot:(NSDictionary *)snapshot error:(NSString *)error;
@end

namespace {
class ExtensionsContextReady final : public CefCompletionCallback {
public:
  ExtensionsContextReady(NCExtensionsView *owner, NSUInteger generation)
     : owner_(owner), generation_(generation) {}
  void OnComplete() override { [owner_ startManager:generation_]; }
private:
  __weak NCExtensionsView *owner_;
  NSUInteger generation_;
  IMPLEMENT_REFCOUNTING(ExtensionsContextReady);
};

enum class ExtensionOperation { list, developerOn, developerOff, load, enable, disable, remove, reload };

class AtlasExtensionsClient final : public CefClient, public CefLifeSpanHandler, public CefRequestHandler,
                                    public CefLoadHandler, public CefDevToolsMessageObserver, public CefCommandHandler {
public:
  explicit AtlasExtensionsClient(NCExtensionsView *owner) : owner_(owner) {}
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefCommandHandler> GetCommandHandler() override { return this; }
  bool OnChromeCommand(CefRefPtr<CefBrowser>, int, cef_window_open_disposition_t) override { return true; }
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&,
                     const CefString&, WindowOpenDisposition, bool, const CefPopupFeatures&,
                     CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                     CefRefPtr<CefDictionaryValue>&, bool*) override { return true; }
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&,
                        WindowOpenDisposition, bool) override { return true; }
  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                      bool, bool) override {
    return !frame || !frame->IsMain() || !request || request->GetURL() != kExtensionsURL;
  }
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    ++gBrowserCount;
    gAuxiliaryBrowsers[browser->GetIdentifier()] = browser;
    browser_ = browser;
    observer_ = browser->GetHost()->AddDevToolsMessageObserver(this);
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    observer_ = nullptr;
    browser_ = nullptr;
    pending_ = 0;
    gAuxiliaryBrowsers.erase(browser->GetIdentifier());
    --gBrowserCount;
    if (!gShuttingDown) [owner_ receiveSnapshot:nil error:kExtensionsUnavailable];
  }
  void close() {
    owner_ = nil;
    if (browser_ && browser_->IsValid()) browser_->GetHost()->CloseBrowser(true);
  }
  void OnLoadEnd(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int) override {
    if (frame->IsMain()) perform(ExtensionOperation::list);
  }
  void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode,
                   const CefString&, const CefString&) override {
    if (frame->IsMain()) [owner_ receiveSnapshot:nil error:kExtensionsUnavailable];
  }
  bool open(CefRefPtr<CefRequestContext> context) {
    // Create synchronously once the selected context is initialized, so the
    // Chromium host can be ordered out before AppKit's first display pass.
    CefWindowInfo info;
    info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
    info.hidden = true;
    auto browser = CefBrowserHost::CreateBrowserSync(info, this, kExtensionsURL, CefBrowserSettings(), nullptr, context);
    if (!browser || !browser_ || !browser->IsValid()) return false;
    auto native = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    host_ = native.window;
    NSWindow *host = host_;
    if (!host || host == owner_.window) return false;
    host.alphaValue = 0;
    host.ignoresMouseEvents = YES;
    host.excludedFromWindowsMenu = YES;
    host.collectionBehavior |= NSWindowCollectionBehaviorIgnoresCycle;
    [NSNotificationCenter.defaultCenter addObserver:owner_ selector:@selector(keepControllerHidden:)
                                                 name:NSWindowDidUpdateNotification object:host];
    [host orderOut:nil];
    return observer_ && context->IsSame(browser->GetHost()->GetRequestContext());
  }
  void perform(ExtensionOperation operation, NSString *identifier = nil) {
    if (pending_) return;
    auto frame = browser_ && browser_->IsValid() ? browser_->GetMainFrame() : nullptr;
    if (!frame || !frame->IsValid() || frame->GetURL() != kExtensionsURL || !owner_.window || gShuttingDown) {
      [owner_ receiveSnapshot:nil error:kExtensionsUnavailable]; return;
    }
    const char *operationName = "";
    switch (operation) {
      case ExtensionOperation::list: operationName = "list"; break;
      case ExtensionOperation::developerOn: operationName = "on"; break;
      case ExtensionOperation::developerOff: operationName = "off"; break;
      case ExtensionOperation::load: operationName = "load"; break;
      case ExtensionOperation::enable: operationName = "enable"; break;
      case ExtensionOperation::disable: operationName = "disable"; break;
      case ExtensionOperation::remove: operationName = "remove"; break;
      case ExtensionOperation::reload: operationName = "reload"; break;
    }
    // Only the CEF browser for this exact top-level internal page ever gets
    // these operations. Serialize IDs as data and check profile membership.
    NSData *args = [NSJSONSerialization dataWithJSONObject:@[@(operationName),identifier ?: @""] options:0 error:nil];
    NSString *literal = [[NSString alloc] initWithData:args encoding:NSUTF8StringEncoding];
    const char code[] = R"JS(
(async ([op,id])=>{
  if (location.href !== 'chrome://extensions/') throw Error();
  const api = chrome.developerPrivate;
  const getItems = () => api.getExtensionsInfo({includeDisabled:true,includeTerminated:true});
  let failed = false;
  try {
    if (op === 'on' || op === 'off') {
      await api.updateProfileConfiguration({inDeveloperMode:op==='on'});
    } else if (op === 'load') {
      const p = await api.getProfileConfiguration();
      if (!p.inDeveloperMode || !p.canLoadUnpacked) throw Error();
      if (await api.loadUnpacked({failQuietly:true,populateError:true})) failed = true;
    } else if (op !== 'list') {
      if (!/^[a-p]{32}$/.test(id) || !(await getItems()).some(x=>x.id===id)) throw Error();
      if (op === 'remove') await chrome.management.uninstall(id, {showConfirmDialog:true});
      else if (op === 'reload') {
        // Wait for the unpacked loader's completion before reading its state.
        if (await api.reload(id,{failQuietly:true,populateErrorForUnpacked:true})) failed = true;
      }
      else await chrome.management.setEnabled(id, op==='enable');
    }
  } catch(e) {
    failed = !/cancel(?:ed|led)|user did not accept/i.test(String(e?.message));
  }
  const p = await api.getProfileConfiguration();
  const items = (await getItems()).map(x=>({
    id:x.id, name:x.name, description:x.description, version:x.version,
    enabled:x.state==='ENABLED', unpacked:x.location==='UNPACKED',
    canChange:!x.mustRemainInstalled && x.userMayModify!==false,
    permissions:(x.permissions?.simplePermissions || []).map(v=>v.message).filter(Boolean)
  }));
  return {items, inDeveloperMode:p.inDeveloperMode, canLoadUnpacked:p.canLoadUnpacked,
          developerModeControlled:!!p.isDeveloperModeControlledByPolicy, failed};
})
)JS";
    auto params = CefDictionaryValue::Create();
    params->SetString("expression", CS([NSString stringWithFormat:@"%s(%@)", code, literal]));
    params->SetBool("returnByValue", true);
    params->SetBool("awaitPromise", true);
    params->SetBool("userGesture", operation != ExtensionOperation::list);
    if (operation == ExtensionOperation::list) params->SetDouble("timeout", 10000);
    // Native file/permission prompts use the hidden host as their sheet anchor.
    // Align it with the Atlas window and remove it again on completion.
    NSWindow *window = owner_.window;
    if (operation == ExtensionOperation::remove || operation == ExtensionOperation::enable ||
        operation == ExtensionOperation::load) {
      NSWindow *host = host_;
      [host setFrame:window.frame display:NO];
      [host orderFront:nil];
      host.alphaValue = 0;
    }
    pending_ = ++sequence_;
    if (!browser_->GetHost()->ExecuteDevToolsMethod(pending_, "Runtime.evaluate", params)) {
      pending_ = 0;
      [host_ orderOut:nil];
      [owner_ receiveSnapshot:nil error:kExtensionsUnavailable];
    }
  }
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message, bool success,
                              const void *result, size_t size) override {
    if (!pending_ || message != pending_) return;
    pending_ = 0;
    NSWindow *host = host_;
    if (host.isVisible) {
      BOOL active = host.isKeyWindow;
      [host orderOut:nil];
      if (active && owner_.window.isVisible) [owner_.window makeKeyWindow];
    }
    NSDictionary *snapshot = nil;
    if (success && browser->GetMainFrame() && browser->GetMainFrame()->GetURL() == kExtensionsURL) {
      NSData *data = [NSData dataWithBytes:result length:size];
      NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
      id value = json[@"result"][@"value"];
      if ([value isKindOfClass:NSDictionary.class] && [value[@"items"] isKindOfClass:NSArray.class]) snapshot = value;
    }
    NSString *error = !snapshot ? kExtensionsUnavailable : [snapshot[@"failed"] boolValue]
      ? @"The extension couldn't be changed. Check its permissions or the selected folder and try again." : nil;
    [owner_ receiveSnapshot:snapshot error:error];
  }
private:
  __weak NCExtensionsView *owner_;
  __weak NSWindow *host_;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> observer_;
  int sequence_ = 0, pending_ = 0;
  IMPLEMENT_REFCOUNTING(AtlasExtensionsClient);
};
}

@implementation NCExtensionsView
- (void)keepControllerHidden:(NSNotification *)note {
  NSWindow *host = note.object;
  if (host.alphaValue != 0) host.alphaValue = 0;
}
- (instancetype)initWithFrame:(NSRect)frame profileIdentifier:(NSString *)identifier {
  if ((self = [super initWithFrame:frame])) {
    _identifier = identifier.length ? [[NSUUID alloc] initWithUUIDString:identifier].UUIDString.lowercaseString : @"";
  }
  return self;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window && !_starting && !_manager) [self refreshExtensions];
  else if (!self.window) [self close];
}
- (void)receiveSnapshot:(NSDictionary *)snapshot error:(NSString *)error {
  const NSUInteger generation = _generation;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (generation != self->_generation || !self.onUpdate || !self.window) return;
    // Retry from a fresh, profile-checked controller after a failed load,
    // detached renderer or closed backing browser.
    if (!snapshot) [self close];
    self.onUpdate(snapshot, error);
  });
}
- (void)refreshExtensions {
  if (_starting || !self.window) return;
  if (_manager) { _manager->perform(ExtensionOperation::list); return; }
  if (!_identifier || gShuttingDown || ![NCChromiumRuntime start]) {
    [self receiveSnapshot:nil error:kExtensionsUnavailable]; return;
  }
  auto context = ProfileContext(_identifier, NO, nil);
  _starting = YES;
  if (!context || !context->GetCookieManager(new ExtensionsContextReady(self, ++_generation))) {
    _starting = NO;
    [self receiveSnapshot:nil error:kExtensionsUnavailable];
  }
}
- (void)startManager:(NSUInteger)generation {
  if (gShuttingDown || !_starting || generation != _generation || !self.window) return;
  _starting = NO;
  auto context = ProfileContext(_identifier, NO, nil);
  _manager = new AtlasExtensionsClient(self);
  if (!context || !_manager->open(context)) {
    [self close];
    [self receiveSnapshot:nil error:kExtensionsUnavailable];
  }
}
- (void)setDeveloperMode:(BOOL)enabled { if (_manager) _manager->perform(enabled ? ExtensionOperation::developerOn : ExtensionOperation::developerOff); }
- (void)loadUnpacked { if (_manager) _manager->perform(ExtensionOperation::load); }
- (void)setExtensionEnabled:(BOOL)enabled identifier:(NSString *)identifier {
  if (_manager) _manager->perform(enabled ? ExtensionOperation::enable : ExtensionOperation::disable, identifier);
}
- (void)removeExtension:(NSString *)identifier { if (_manager) _manager->perform(ExtensionOperation::remove, identifier); }
- (void)reloadExtension:(NSString *)identifier { if (_manager) _manager->perform(ExtensionOperation::reload, identifier); }
- (void)close {
  [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidUpdateNotification object:nil];
  ++_generation;
  _starting = NO;
  if (_manager) { _manager->close(); _manager = nullptr; }
}
- (void)dealloc { if (_manager) _manager->close(); }
@end
