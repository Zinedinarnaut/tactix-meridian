// Included in BrowserClient only in the XPC executable. CEF calls these on
// its UI thread, which is the service main thread, never the SwiftUI thread.
CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
void GetViewRect(CefRefPtr<CefBrowser>, CefRect& rect) override {
  NSSize size = owner_.bounds.size;
  rect = CefRect(0, 0, std::max(1, (int)size.width), std::max(1, (int)size.height));
}
bool GetScreenPoint(CefRefPtr<CefBrowser>, int x, int y, int& sx, int& sy) override {
  NSPoint origin = owner_.atViewport.screenOrigin;
  sx = origin.x + x; sy = origin.y + y;
  return true;
}
bool GetScreenInfo(CefRefPtr<CefBrowser>, CefScreenInfo& info) override {
  ATViewport *view = owner_.atViewport;
  if (!view) return false;
  info.device_scale_factor = view.scale;
  info.depth = 32;
  info.depth_per_component = 8;
  info.rect = CefRect(0, 0, view.screenSize.width, view.screenSize.height);
  info.available_rect = info.rect;
  return true;
}
void OnPopupShow(CefRefPtr<CefBrowser>, bool show) override { [owner_.atViewport showPopup:show]; }
void OnPopupSize(CefRefPtr<CefBrowser>, const CefRect& rect) override {
  [owner_.atViewport popupRect:NSMakeRect(rect.x,rect.y,rect.width,rect.height)];
}
void OnPaint(CefRefPtr<CefBrowser>, PaintElementType type, const RectList&,
             const void *bytes, int w, int h) override {
  [owner_.atViewport paint:bytes source:nullptr width:w height:h popup:type==PET_POPUP];
}
void OnAcceleratedPaint(CefRefPtr<CefBrowser>, PaintElementType type, const RectList&,
                        const CefAcceleratedPaintInfo& info) override {
  auto surface = (IOSurfaceRef)info.shared_texture_io_surface;
  if (!surface) return;
  const auto& rect = info.extra.visible_rect;
  size_t w = rect.width > 0 ? rect.width : IOSurfaceGetWidth(surface);
  size_t h = rect.height > 0 ? rect.height : IOSurfaceGetHeight(surface);
  [owner_.atViewport paint:nullptr source:surface width:w height:h popup:type==PET_POPUP];
}
bool OnCursorChange(CefRefPtr<CefBrowser>, CefCursorHandle, cef_cursor_type_t type,
                    const CefCursorInfo&) override {
  NSString *name = @"arrow";
  switch (type) {
    case CT_IBEAM: case CT_VERTICALTEXT: name = @"text"; break;
    case CT_HAND: name = @"link"; break;
    case CT_CROSS: name = @"cross"; break;
    case CT_GRAB: name = @"grab"; break;
    case CT_GRABBING: name = @"grabbing"; break;
    case CT_NOTALLOWED: name = @"blocked"; break;
    case CT_EASTWESTRESIZE: case CT_COLUMNRESIZE: name = @"horizontal"; break;
    case CT_NORTHSOUTHRESIZE: case CT_ROWRESIZE: name = @"vertical"; break;
    default: break;
  }
  [owner_.atViewport send:@"cursor" body:@{@"name":name}];
  return true;
}
void OnImeCompositionRangeChanged(CefRefPtr<CefBrowser>, const CefRange&, const RectList& bounds) override {
  if (bounds.empty()) return;
  auto rect = bounds.back();
  [owner_.atViewport send:@"caret" body:@{@"x":@(rect.x),@"y":@(rect.y),@"h":@(rect.height)}];
}
void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int, const CefString&) override {
  [owner_ notifyError:@"The web page stopped responding. Reload to try again."];
}

// CEF callbacks never cross XPC. Each client response must match a pending
// unguessable token on this tab. A late response cannot affect a new prompt.
private:
  NSString *atMenuID_ = nil, *atFileID_ = nil, *atDialogID_ = nil, *atSaveID_ = nil;
  CefRefPtr<CefRunContextMenuCallback> atMenuCallback_;
  CefRefPtr<CefFileDialogCallback> atFileCallback_;
  CefRefPtr<CefJSDialogCallback> atDialogCallback_;
  CefRefPtr<CefBeforeDownloadCallback> atSaveCallback_;
  std::set<int> atEnabledCommands_;
  NSArray *atMenuItems(CefRefPtr<CefMenuModel> model, int depth) {
    NSMutableArray *items = [NSMutableArray array];
    if (!model || depth > 4) return items;
    for (size_t i = 0; i < std::min<size_t>(model->GetCount(), 128); ++i) {
      auto type = model->GetTypeAt(i);
      if (type == MENUITEMTYPE_SEPARATOR) { [items addObject:@{}]; continue; }
      int command = model->GetCommandIdAt(i);
      BOOL enabled = model->IsEnabledAt(i);
      NSMutableDictionary *item = [@{@"title":NS(model->GetLabelAt(i)),@"id":@(command),
          @"enabled":@(enabled),@"checked":@(model->IsCheckedAt(i))} mutableCopy];
      if (type == MENUITEMTYPE_SUBMENU)
        item[@"items"] = atMenuItems(model->GetSubMenuAt(i),depth+1);
      else if (enabled) atEnabledCommands_.insert(command);
      [items addObject:item];
    }
    return items;
  }
public:
bool atMenu(CefRefPtr<CefMenuModel> model, CefRefPtr<CefContextMenuParams> params,
            CefRefPtr<CefRunContextMenuCallback> callback) {
  if (!owner_ || owner_.atViewport.hidden || atMenuCallback_) { callback->Cancel(); return true; }
  atEnabledCommands_.clear();
  atMenuCallback_ = callback;
  atMenuID_ = NSUUID.UUID.UUIDString;
  [owner_.atViewport send:@"menu" body:@{@"token":atMenuID_,@"x":@(params->GetXCoord()),
      @"y":@(params->GetYCoord()), @"items":atMenuItems(model,0)}];
  return true;
}
bool atDownload(CefRefPtr<CefBeforeDownloadCallback> callback, const CefString& name) {
  if (!owner_ || atSaveCallback_) return true;
  atSaveCallback_ = callback;
  atSaveID_ = NSUUID.UUID.UUIDString;
  [owner_.atViewport send:@"save" body:@{@"token":atSaveID_,@"name":NS(name).lastPathComponent ?: @"Download"}];
  return true;
}
bool OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode mode, const CefString&,
                  const CefString& proposed, const std::vector<CefString>&,
                  const std::vector<CefString>&, const std::vector<CefString>&,
                  CefRefPtr<CefFileDialogCallback> callback) override {
  if (!owner_ || owner_.atViewport.hidden || atFileCallback_) { callback->Cancel(); return true; }
  atFileCallback_ = callback;
  atFileID_ = NSUUID.UUID.UUIDString;
  [owner_.atViewport send:mode==FILE_DIALOG_SAVE ? @"save" : @"open"
             body:@{@"token":atFileID_,@"name":NS(proposed).lastPathComponent ?: @"",
                    @"multiple":@(mode==FILE_DIALOG_OPEN_MULTIPLE),@"folder":@(mode==FILE_DIALOG_OPEN_FOLDER)}];
  return true;
}
bool atDialog(NSString *origin, NSString *kind, NSString *text, NSString *value,
              CefRefPtr<CefJSDialogCallback> callback) {
  if (!owner_ || owner_.atViewport.hidden || atDialogCallback_) { callback->Continue(false,{}); return true; }
  atDialogCallback_ = callback;
  atDialogID_ = NSUUID.UUID.UUIDString;
  [owner_.atViewport send:@"dialog" body:@{@"token":atDialogID_,@"kind":kind,
      @"origin":[NSURL URLWithString:origin].host ?: @"Website",
      @"message":[text substringToIndex:MIN(2048,text.length)],@"value":[value substringToIndex:MIN(4096,value.length)]}];
  return true;
}
bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString& origin, JSDialogType type,
                const CefString& message, const CefString& value, CefRefPtr<CefJSDialogCallback> callback,
                bool&) override {
  return atDialog(NS(origin), type==JSDIALOGTYPE_ALERT ? @"alert" :
      type==JSDIALOGTYPE_CONFIRM ? @"confirm" : @"prompt", NS(message), NS(value), callback);
}
void OnResetDialogState(CefRefPtr<CefBrowser>) override {
  if (atDialogID_) [owner_.atViewport send:@"dismiss" body:@{@"token":atDialogID_}];
  atDialogID_ = nil; atDialogCallback_ = nullptr;
}
void atRespond(NSDictionary *response) {
  NSString *token = ATString(response[@"token"]);
  if (!ATIdentifier(token)) return;
  if ([token isEqual:atMenuID_]) {
    auto callback = atMenuCallback_; atMenuCallback_ = nullptr; atMenuID_ = nil;
    int command = [response[@"command"] intValue];
    if (response[@"command"] && atEnabledCommands_.count(command)) callback->Continue(command, EVENTFLAG_NONE);
    else callback->Cancel();
  } else if ([token isEqual:atSaveID_]) {
    auto callback = atSaveCallback_; atSaveCallback_ = nullptr; atSaveID_ = nil;
    NSString *path = ATString(response[@"path"]);
    if (path.isAbsolutePath) callback->Continue(CS(path),false);
  } else if ([token isEqual:atFileID_]) {
    auto callback = atFileCallback_; atFileCallback_ = nullptr; atFileID_ = nil;
    std::vector<CefString> paths;
    if (ATString(response[@"path"]).isAbsolutePath) paths.push_back(CS(response[@"path"]));
    if ([response[@"paths"] isKindOfClass:NSArray.class])
      for (id path in response[@"paths"]) if (ATString(path).isAbsolutePath) paths.push_back(CS(path));
    if (paths.empty()) callback->Cancel(); else callback->Continue(paths);
  } else if ([token isEqual:atDialogID_]) {
    auto callback = atDialogCallback_; atDialogCallback_ = nullptr; atDialogID_ = nil;
    callback->Continue([response[@"accepted"] boolValue],CS(ATString(response[@"value"])));
  }
}
void atCancel() {
  for (NSString *token in @[atMenuID_ ?: @"",atFileID_ ?: @"",atDialogID_ ?: @"",atSaveID_ ?: @""])
    if (token.length) atRespond(@{@"token":token});
}
