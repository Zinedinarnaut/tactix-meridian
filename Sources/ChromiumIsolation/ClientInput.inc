// AppKit stays the first responder. CEF receives view coordinates in points,
// physical key codes, Cocoa text input, and the current button/modifier state.
- (void)updateTrackingAreas {
  if (_tracking) [self removeTrackingArea:_tracking];
  _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
      options:NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect|NSTrackingMouseEnteredAndExited|
              NSTrackingMouseMoved|NSTrackingCursorUpdate|NSTrackingEnabledDuringMouseDrag owner:self userInfo:nil];
  [self addTrackingArea:_tracking];
  [super updateTrackingAreas];
}
- (void)atCursor:(NSString *)name {
  _cursor = @{@"text":NSCursor.IBeamCursor,@"link":NSCursor.pointingHandCursor,@"cross":NSCursor.crosshairCursor,
      @"grab":NSCursor.openHandCursor,@"grabbing":NSCursor.closedHandCursor,@"blocked":NSCursor.operationNotAllowedCursor,
      @"horizontal":NSCursor.resizeLeftRightCursor,@"vertical":NSCursor.resizeUpDownCursor}[name] ?: NSCursor.arrowCursor;
  if (self.window.isKeyWindow && !self.atHidden &&
      NSPointInRect([self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil],self.visibleRect)) [_cursor set];
}
- (void)cursorUpdate:(NSEvent *)event { [_cursor set]; }
- (void)mouseEvent:(NSEvent *)event kind:(NSString *)kind {
  if ([kind isEqual:@"down"]) {
    [self.window makeFirstResponder:self];
    id<NCChromiumViewDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(chromiumViewDidPress:)]) [delegate chromiumViewDidPress:self];
  }
  NSPoint location = [self convertPoint:event.locationInWindow fromView:nil];
  NSMutableDictionary *info = [@{@"kind":kind,@"x":@(floor(location.x)),@"y":@(floor(location.y)),
      @"flags":@(event.modifierFlags),@"buttons":@(NSEvent.pressedMouseButtons)} mutableCopy];
  if ([kind isEqual:@"down"] || [kind isEqual:@"up"]) {
    // AppKit's semantic right-click events may carry buttonNumber == 0
    // (including synthesized events and some secondary-click mappings).
    BOOL secondary = event.type == NSEventTypeRightMouseDown || event.type == NSEventTypeRightMouseUp ||
        ((event.modifierFlags & NSEventModifierFlagControl) && event.buttonNumber == 0);
    NSInteger button = secondary ? 1 : event.buttonNumber;
    if (button < 0 || button > 2) return;
    NSUInteger pressed = NSEvent.pressedMouseButtons;
    if ([kind isEqual:@"down"]) pressed |= 1UL << button;
    else pressed &= ~(1UL << button);
    info[@"button"] = @(button);
    info[@"buttons"] = @(pressed);
    info[@"clicks"] = @(event.clickCount);
  } else if ([kind isEqual:@"scroll"]) {
    double factor = event.hasPreciseScrollingDeltas ? 1.0 : 40.0;
    _wheelX += event.scrollingDeltaX * factor;
    _wheelY += event.scrollingDeltaY * factor;
    int x = trunc(_wheelX), y = trunc(_wheelY);
    _wheelX -= x; _wheelY -= y;
    if (!x && !y) return;
    info[@"dx"] = @(x); info[@"dy"] = @(y);
  }
  [self send:@"input" body:info];
}
- (void)mouseDown:(NSEvent *)event { [self mouseEvent:event kind:@"down"]; }
- (void)mouseUp:(NSEvent *)event { [self mouseEvent:event kind:@"up"]; }
- (void)rightMouseDown:(NSEvent *)event { [self mouseEvent:event kind:@"down"]; }
- (void)rightMouseUp:(NSEvent *)event { [self mouseEvent:event kind:@"up"]; }
- (void)otherMouseDown:(NSEvent *)event { [self mouseEvent:event kind:@"down"]; }
- (void)otherMouseUp:(NSEvent *)event { [self mouseEvent:event kind:@"up"]; }
- (void)mouseMoved:(NSEvent *)event { [self mouseEvent:event kind:@"move"]; }
- (void)mouseDragged:(NSEvent *)event { [self mouseEvent:event kind:@"move"]; }
- (void)otherMouseDragged:(NSEvent *)event { [self mouseEvent:event kind:@"move"]; }
- (void)rightMouseDragged:(NSEvent *)event { [self mouseEvent:event kind:@"move"]; }
- (void)mouseEntered:(NSEvent *)event { [_cursor set]; [self mouseEvent:event kind:@"move"]; }
- (void)mouseExited:(NSEvent *)event { [NSCursor.arrowCursor set]; [self mouseEvent:event kind:@"leave"]; }
- (void)scrollWheel:(NSEvent *)event { [self mouseEvent:event kind:@"scroll"]; }
- (void)editCommand:(NSString *)command { [self send:@"input" body:@{@"kind":@"edit",@"text":command}]; }
- (void)copy:(id)sender { [self editCommand:@"copy"]; }
- (void)cut:(id)sender { [self editCommand:@"cut"]; }
- (void)paste:(id)sender { [self editCommand:@"paste"]; }
- (void)selectAll:(id)sender { [self editCommand:@"selectAll"]; }
- (void)undo:(id)sender { [self editCommand:@"undo"]; }
- (void)redo:(id)sender { [self editCommand:@"redo"]; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
  if (self.window.firstResponder==self && event.type==NSEventTypeKeyDown) {
    NSUInteger flags = event.modifierFlags & (NSEventModifierFlagShift|NSEventModifierFlagOption|
        NSEventModifierFlagControl|NSEventModifierFlagCommand);
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    NSString *command = nil;
    if (flags==NSEventModifierFlagCommand)
      command = @{@"a":@"selectAll",@"x":@"cut",@"c":@"copy",@"v":@"paste",@"z":@"undo"}[key];
    if (flags==(NSEventModifierFlagCommand|NSEventModifierFlagShift) && [key isEqual:@"z"]) command = @"redo";
    if (command) { [self editCommand:command]; return YES; }
  }
  return [super performKeyEquivalent:event];
}
- (void)keyboardEvent:(NSEvent *)event kind:(NSString *)kind text:(NSString *)text {
  BOOL modifier = event.type == NSEventTypeFlagsChanged;
  NSString *plain = modifier ? @"" : event.charactersIgnoringModifiers ?: @"";
  int vk = plain.length ? [plain.uppercaseString characterAtIndex:0] : 0;
  switch (event.keyCode) {
    case 36: case 76: vk=13; break;
    case 48: vk=9; break;
    case 51: vk=8; break;
    case 53: vk=27; break;
    case 117: vk=46; break;
    case 123: vk=37; break;
    case 124: vk=39; break;
    case 125: vk=40; break;
    case 126: vk=38; break;
    case 115: vk=36; break;
    case 119: vk=35; break;
    case 116: vk=33; break;
    case 121: vk=34; break;
    default: break;
  }
  [self send:@"input" body:@{@"kind":kind,@"code":@(event.keyCode),@"virtual":@(vk),
      @"flags":@(event.modifierFlags),@"repeat":@(!modifier && event.isARepeat),@"text":text ?: @"",@"plain":plain}];
}
- (void)keyDown:(NSEvent *)event {
  if (!_marked.length) [self keyboardEvent:event kind:@"keyDown" text:event.characters];
  if (event.modifierFlags & NSEventModifierFlagCommand) return;
  _interpreting = event;
  [self interpretKeyEvents:@[event]];
  _interpreting = nil;
}
- (void)keyUp:(NSEvent *)event { [self keyboardEvent:event kind:@"keyUp" text:event.characters]; }
- (void)flagsChanged:(NSEvent *)event {
  NSInteger vk = event.keyCode;
  NSEventModifierFlags flag = vk==56 || vk==60 ? NSEventModifierFlagShift :
      vk==59 || vk==62 ? NSEventModifierFlagControl : vk==58 || vk==61 ? NSEventModifierFlagOption :
      vk==54 || vk==55 ? NSEventModifierFlagCommand : NSEventModifierFlagCapsLock;
  [self keyboardEvent:event kind:(event.modifierFlags & flag) ? @"keyDown" : @"keyUp" text:@""];
}
- (void)doCommandBySelector:(SEL)selector {
  // Non-printing edit commands were already delivered by the raw key event.
  if (_interpreting && (selector==@selector(insertNewline:) || selector==@selector(insertTab:)))
    [self keyboardEvent:_interpreting kind:@"char" text:_interpreting.characters];
}
- (void)insertText:(id)value replacementRange:(NSRange)range {
  NSString *text = [value isKindOfClass:NSAttributedString.class] ? [value string] : ATString(value);
  if (_interpreting && !_marked.length && text.length==1) [self keyboardEvent:_interpreting kind:@"char" text:text];
  else [self send:@"input" body:@{@"kind":@"commit",@"text":text}];
  _marked = nil;
}
- (void)setMarkedText:(id)value selectedRange:(NSRange)selected replacementRange:(NSRange)replacement {
  _marked = [value isKindOfClass:NSAttributedString.class] ? [value string] : ATString(value);
  _selection = selected;
  [self send:@"input" body:@{@"kind":@"mark",@"text":_marked,@"start":@(selected.location),@"end":@(NSMaxRange(selected))}];
}
- (void)unmarkText { _marked = nil; [self send:@"input" body:@{@"kind":@"unmark"}]; }
- (BOOL)hasMarkedText { return _marked.length > 0; }
- (NSRange)markedRange { return _marked.length ? NSMakeRange(0,_marked.length) : NSMakeRange(NSNotFound,0); }
- (NSRange)selectedRange { return _marked.length ? _selection : NSMakeRange(NSNotFound,0); }
- (NSArray *)validAttributesForMarkedText { return @[]; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual { return nil; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
  if (actual) *actual = range;
  return [self.window convertRectToScreen:[self convertRect:_caret toView:nil]];
}
