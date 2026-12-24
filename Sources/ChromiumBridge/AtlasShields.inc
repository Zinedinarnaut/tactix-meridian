// Included only in the isolated browser host. The signed bundle supplies
// immutable lists. No requests, browsing data or keys go to a filter service.
using ShieldEngine = std::shared_ptr<AtlasShields>;
ShieldEngine gShields;

AtlasShieldBytes Span(std::string_view bytes) { return {bytes.data(), bytes.size()}; }

bool StartShields() {
  bool enabled = gMeshPort != 0;
#if defined(ATLAS_ISOLATION_TEST)
  enabled |= [[NSBundle.mainBundle objectForInfoDictionaryKey:@"AtlasTestShields"] boolValue];
#endif
  if (!enabled) { gShields.reset(); return true; }
  auto list = [](NSString *name) {
    NSURL *url = [NSBundle.mainBundle URLForResource:name withExtension:@"txt" subdirectory:@"Shields"];
    return url ? [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil] : nil;
  };
  NSData *ads = list(@"easylist");
  NSData *privacy = list(@"easyprivacy");
  if (!ads.length || !privacy.length) return false;
  auto *engine = atlas_shields_new({static_cast<const char *>(ads.bytes), ads.length},
                                   {static_cast<const char *>(privacy.bytes), privacy.length});
  if (!engine) return false;
  gShields.reset(engine, atlas_shields_free);
  return true;
}

bool WebRequest(std::string_view url) {
  return url.starts_with("https://") || url.starts_with("http://") ||
         url.starts_with("wss://") || url.starts_with("ws://");
}

std::string_view ResourceName(cef_resource_type_t type, std::string_view url) {
  if (url.starts_with("ws://") || url.starts_with("wss://")) return "websocket";
  switch (type) {
    case RT_MAIN_FRAME: case RT_NAVIGATION_PRELOAD_MAIN_FRAME: return "document";
    case RT_SUB_FRAME: case RT_NAVIGATION_PRELOAD_SUB_FRAME: return "sub_frame";
    case RT_SCRIPT: case RT_WORKER: case RT_SHARED_WORKER: case RT_SERVICE_WORKER: return "script";
    case RT_IMAGE: case RT_FAVICON: return "image";
    case RT_STYLESHEET: return "stylesheet";
    case RT_FONT_RESOURCE: return "font";
    case RT_OBJECT: case RT_PLUGIN_RESOURCE: return "object";
    case RT_XHR: return "xhr";
    case RT_PING: return "ping";
    case RT_CSP_REPORT: return "csp_report";
    case RT_MEDIA: return "media";
    default: return "other";
  }
}

// A fresh counter per navigation prevents late subresource completions
// from being attributed to the next site. Only a count crosses XPC.
struct ShieldPage : std::enable_shared_from_this<ShieldPage> {
  explicit ShieldPage(void (^update)()) : update_([update copy]) {}
  std::atomic<uint64_t> blocked{0};
  // CEF may retry a blocked speculative load when its parser reaches the
  // same tag. Count unique resource URLs without retaining the URL strings.
  void record(const std::string& url) {
    if (seen_.size() < 16384 && !seen_.insert(std::hash<std::string>{}(url)).second) return;
    ++blocked;
    if (queued_.exchange(true)) return;
    auto page = shared_from_this();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      page->queued_ = false;
      page->update_();
    });
  }
private:
  std::set<size_t> seen_; // IO thread only
  std::atomic<bool> queued_{false};
  void (^update_)();
};

class ShieldRequest final : public CefResourceRequestHandler, public CefCookieAccessFilter {
public:
  ShieldRequest(std::string source, std::string top, std::shared_ptr<ShieldPage> page)
      : engine_(gShields), source_(std::move(source)), top_(std::move(top)), page_(std::move(page)) {}

  ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
      CefRefPtr<CefRequest> request, CefRefPtr<CefCallback>) override {
    const auto url = request->GetURL().ToString();
    if (!WebRequest(url)) return RV_CONTINUE;
    if (deny(request, url)) return RV_CANCEL;
    if (!request->IsReadOnly()) {
      request->SetHeaderByName("Sec-GPC", "1", true);
      if (thirdParty(request, url))
        request->SetReferrer(CefString(), REFERRER_POLICY_NO_REFERRER);
    }
    return RV_CONTINUE;
  }
  void OnResourceRedirect(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                          CefRefPtr<CefResponse>, CefString& newURL) override {
    auto url = newURL.ToString();
    if (WebRequest(url) && deny(request, url)) newURL = "about:blank";
  }
  CefRefPtr<CefCookieAccessFilter> GetCookieAccessFilter(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                        CefRefPtr<CefRequest>) override { return this; }
  bool CanSendCookie(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                     const CefCookie&) override { return !thirdParty(request, request->GetURL().ToString()); }
  bool CanSaveCookie(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                     CefRefPtr<CefResponse>, const CefCookie&) override {
    return !thirdParty(request, request->GetURL().ToString());
  }
  void OnProtocolExecution(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest>,
                           bool& allow) override { allow = false; }
private:
  bool thirdParty(CefRefPtr<CefRequest> request, const std::string& url) const {
    if (top_.empty() || ResourceName(request->GetResourceType(), url) == "document") return false;
    return atlas_shields_cross_site(Span(url), Span(top_)) == 1;
  }
  bool deny(CefRefPtr<CefRequest> request, const std::string& url) {
    const auto type = ResourceName(request->GetResourceType(), url);
    // Preserve deliberate navigations, redirects during sign-in and downloads.
    if (type == "document") return false;
    auto method = request->GetMethod().ToString();
    if (atlas_shields_check(engine_.get(), Span(url), Span(source_), Span(type), Span(method)) != 1)
      return false;
    if (page_ && !counted_) { counted_ = true; page_->record(url); }
    return true;
  }
  const ShieldEngine engine_;
  const std::string source_, top_;
  const std::shared_ptr<ShieldPage> page_;
  bool counted_ = false;
  IMPLEMENT_REFCOUNTING(ShieldRequest);
};

CefRefPtr<CefResourceRequestHandler> FilterRequest(CefRefPtr<CefBrowser> browser,
    CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request, const CefString& initiator, std::shared_ptr<ShieldPage> page = {}) {
  if (!gShields || !request || !WebRequest(request->GetURL().ToString())) return nullptr;
  // Chromium can start parser preloads before GetMainFrame() reflects a
  // cross-site navigation. Prefer the request's own top-level site. An
  // iframe's initiator is never sufficient evidence of first-party access.
  auto source = initiator.ToString();
  auto top = request->GetFirstPartyForCookies().ToString();
  if (!WebRequest(top) && frame && frame->IsMain() && WebRequest(source)) top = source;
  if (!WebRequest(top) && browser) {
    auto main = browser->GetMainFrame();
    if (main) top = main->GetURL().ToString();
  }
  if (!WebRequest(source)) source = WebRequest(top) ? top : std::string();
  if (!WebRequest(top)) top = source;
  return new ShieldRequest(std::move(source), std::move(top), std::move(page));
}

void ApplyCosmetics(CefRefPtr<CefFrame> frame) {
  if (!gShields || !frame || !frame->IsValid()) return;
  const auto url = frame->GetURL().ToString();
  if (!WebRequest(url)) return;
  std::string css(512 * 1024, '\0');
  auto len = atlas_shields_css(gShields.get(), Span(url), {}, {}, css.data(), css.size());
  if (!len || len > css.size()) return;
  // Only stylesheet text crosses into the renderer. JSON escaping protects
  // the boundary even for selectors containing quotes or line breaks.
  NSString *style = [[NSString alloc] initWithBytes:css.data() length:len encoding:NSUTF8StringEncoding];
  if (!style) return;
  NSData *args = [NSJSONSerialization dataWithJSONObject:@[NS(frame->GetURL()),style] options:0 error:nil];
  if (!args) return;
  const std::string call = R"JS((([expected,css])=>{
    if (location.href !== expected || document.contentType !== 'text/html') return;
    try {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(css);
      document.adoptedStyleSheets = [...document.adoptedStyleSheets,sheet];
    } catch {
      const sheet = document.createElement('style');
      sheet.textContent = css;
      (document.head || document.documentElement)?.append(sheet);
    }
  })()JS" + std::string(static_cast<const char *>(args.bytes),args.length) + ");";
  frame->ExecuteJavaScript(call, frame->GetURL(), 0);
}
