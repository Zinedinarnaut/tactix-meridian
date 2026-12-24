// Included only in the service's NCChromiumView implementation.
- (void)atUpdateGeometry:(NSDictionary *)geometry {
  ATViewport *viewport = self.atViewport;
  BOOL hidden = viewport.hidden, focused = viewport.focused;
  int frameRate = viewport.frameRate;
  CGFloat scale = viewport.scale;
  NSSize size = self.bounds.size;
  NSPoint origin = viewport.screenOrigin;
  [viewport update:geometry];
  if (geometry) {
    int w = std::clamp([geometry[@"width"] intValue],1,8192);
    int h = std::clamp([geometry[@"height"] intValue],1,8192);
    if (!ATDimensions(ceil(w*viewport.scale),ceil(h*viewport.scale))) return;
    [self setFrameSize:NSMakeSize(w,h)];
  }
  if (!_client || !_client->browser() || _closed) return;
  auto host = _client->browser()->GetHost();
  if (frameRate != viewport.frameRate || !geometry)
    host->SetWindowlessFrameRate(viewport.frameRate);
  if (!geometry || hidden != viewport.hidden) host->WasHidden(viewport.hidden);
  if (!geometry || scale != viewport.scale || !NSEqualPoints(origin,viewport.screenOrigin))
    host->NotifyScreenInfoChanged();
  if (!geometry || scale != viewport.scale || !NSEqualSizes(size,self.bounds.size)) host->WasResized();
  if (!geometry || focused != viewport.focused) host->SetFocus(viewport.focused);
  if (!viewport.hidden && (!geometry || hidden)) {
    viewport.needsRepaint = YES;
    [self atRequestRepaint];
  }
}
- (void)atRequestRepaint {
  ATViewport *viewport = self.atViewport;
  if (!_client || !_client->browser() || _closed || viewport.hidden) return;
  auto host = _client->browser()->GetHost();
  if (viewport.needsPopupRepaint) {
    viewport.needsPopupRepaint = NO;
    host->Invalidate(PET_POPUP);
  }
  if (viewport.needsRepaint) {
    viewport.needsRepaint = NO;
    host->Invalidate(PET_VIEW);
  }
}
- (void)atRespond:(NSDictionary *)response {
  if ([self.atViewport completeImageSave:response]) return;
  if (_client && !_closed) _client->atRespond(response);
}
- (void)atInput:(NSDictionary *)event {
  if (!_client || !_client->browser() || _closed || self.atViewport.hidden) return;
  auto browser = _client->browser();
  auto host = browser->GetHost();
  NSString *kind = ATString(event[@"kind"]);
  // The OSR browser lives in a different, normally inactive application.
  // Selecting a DOM input alone does not give its renderer IME focus.
  // Reassert it on a real click or composition and when the native responder
  // starts typing before the window-key notification has crossed XPC.
  if ([kind isEqual:@"down"] || [kind isEqual:@"commit"] || [kind isEqual:@"mark"] ||
      ([kind isEqual:@"keyDown"] && !self.atViewport.focused)) {
    self.atViewport.focused = YES;
    host->SetFocus(true);
  }
  uint64_t flags = [event[@"flags"] unsignedLongLongValue];
  uint32_t mods = 0;
  if (flags & NSEventModifierFlagCapsLock) mods |= EVENTFLAG_CAPS_LOCK_ON;
  if (flags & NSEventModifierFlagShift) mods |= EVENTFLAG_SHIFT_DOWN;
  if (flags & NSEventModifierFlagControl) mods |= EVENTFLAG_CONTROL_DOWN;
  if (flags & NSEventModifierFlagOption) mods |= EVENTFLAG_ALT_DOWN;
  if (flags & NSEventModifierFlagCommand) mods |= EVENTFLAG_COMMAND_DOWN;
  if (flags & NSEventModifierFlagNumericPad) mods |= EVENTFLAG_IS_KEY_PAD;
  if ([event[@"repeat"] boolValue]) mods |= EVENTFLAG_IS_REPEAT;
  NSString *text = ATString(event[@"text"]);
  if ([kind isEqual:@"keyDown"] || [kind isEqual:@"keyUp"] || [kind isEqual:@"char"]) {
    CefKeyEvent key;
    key.type = [kind isEqual:@"keyUp"] ? KEYEVENT_KEYUP : [kind isEqual:@"char"] ? KEYEVENT_CHAR : KEYEVENT_RAWKEYDOWN;
    key.modifiers = mods;
    key.native_key_code = [event[@"code"] intValue];
    key.windows_key_code = [event[@"virtual"] intValue];
    NSString *plain = ATString(event[@"plain"]);
    key.character = text.length ? [text characterAtIndex:0] : 0;
    key.unmodified_character = plain.length ? [plain characterAtIndex:0] : key.character;
    host->SendKeyEvent(key);
  } else if ([kind isEqual:@"commit"]) {
    host->ImeCommitText(CS(text),CefRange(UINT32_MAX,UINT32_MAX),0);
  } else if ([kind isEqual:@"mark"]) {
    uint32_t start = MIN(text.length,[event[@"start"] unsignedIntValue]);
    uint32_t end = MIN(text.length,[event[@"end"] unsignedIntValue]);
    host->ImeSetComposition(CS(text),{},CefRange(UINT32_MAX,UINT32_MAX),CefRange(start,end));
  } else if ([kind isEqual:@"unmark"]) {
    host->ImeFinishComposingText(false);
  } else if ([kind isEqual:@"edit"]) {
    auto frame = browser->GetFocusedFrame();
    if (!frame) return;
    if ([text isEqual:@"copy"]) frame->Copy();
    else if ([text isEqual:@"cut"]) frame->Cut();
    else if ([text isEqual:@"paste"]) frame->Paste();
    else if ([text isEqual:@"selectAll"]) frame->SelectAll();
    else if ([text isEqual:@"undo"]) frame->Undo();
    else if ([text isEqual:@"redo"]) frame->Redo();
  } else {
    CefMouseEvent mouse;
    mouse.x = [event[@"x"] intValue]; mouse.y = [event[@"y"] intValue];
    mouse.modifiers = mods;
    int buttons = [event[@"buttons"] intValue];
    if (buttons & 1) mouse.modifiers |= EVENTFLAG_LEFT_MOUSE_BUTTON;
    if (buttons & 2) mouse.modifiers |= EVENTFLAG_RIGHT_MOUSE_BUTTON;
    if (buttons & 4) mouse.modifiers |= EVENTFLAG_MIDDLE_MOUSE_BUTTON;
    if ([kind isEqual:@"move"] || [kind isEqual:@"leave"]) {
      host->SendMouseMoveEvent(mouse,[kind isEqual:@"leave"]);
    } else if ([kind isEqual:@"scroll"]) {
      host->SendMouseWheelEvent(mouse,[event[@"dx"] intValue],[event[@"dy"] intValue]);
    } else if ([kind isEqual:@"down"] || [kind isEqual:@"up"]) {
      int button = [event[@"button"] intValue];
      host->SendMouseClickEvent(mouse,button==1 ? MBT_RIGHT : button==2 ? MBT_MIDDLE : MBT_LEFT,
                                [kind isEqual:@"up"],std::clamp([event[@"clicks"] intValue],1,3));
    }
  }
}
