#import "Prompts.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#ifdef ATLAS_ISOLATION_TEST
NSDictionary *(^ATFixtureChoice)(NSString *, NSDictionary *) = nil;
#endif
@implementation ATPrompts {
  __weak NSView *_view;
  __weak ATSession *_session;
  NSString *_tab, *_token;
  NSWindow *_sheet;
  NSMenu *_menu;
  NSNumber *_selected;
}
- (instancetype)initWithView:(NSView *)view session:(ATSession *)session tab:(NSString *)tab {
  if ((self = [super init])) { _view = view; _session = session; _tab = tab; }
  return self;
}
- (void)respond:(NSString *)token values:(NSDictionary *)values {
  if (![_token isEqual:token]) return;
  _token = nil; _sheet = nil; _menu = nil; _selected = nil;
  NSMutableDictionary *response = [values mutableCopy] ?: [NSMutableDictionary dictionary];
  response[@"token"] = token;
  [_session send:@"respond" tab:_tab body:response];
}
- (void)cancel {
  if (!_token) return;
  NSWindow *sheet = _sheet;
  NSMenu *menu = _menu;
  [self respond:_token values:nil];
  [menu cancelTracking];
  if (sheet.sheetParent) [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseCancel];
}
- (void)selected:(NSMenuItem *)item { _selected = @(item.tag); }
- (NSMenu *)menu:(NSArray *)items {
  NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
  menu.autoenablesItems = NO;
  for (NSDictionary *spec in items) {
    if (!spec.count) { [menu addItem:NSMenuItem.separatorItem]; continue; }
    NSString *title = [ATString(spec[@"title"]) stringByReplacingOccurrencesOfString:@"&" withString:@""];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(selected:) keyEquivalent:@""];
    item.tag = [spec[@"id"] integerValue];
    item.enabled = [spec[@"enabled"] boolValue];
    item.state = [spec[@"checked"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    item.target = self;
    if (spec[@"items"]) item.submenu = [self menu:spec[@"items"]];
    [menu addItem:item];
  }
  return menu;
}
- (void)receive:(NSString *)op body:(NSDictionary *)body {
  if ([op isEqual:@"imageError"]) {
    NSWindow *window = _view.window;
    if (!window.isVisible || window.attachedSheet) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Meridian couldn’t complete the image action.";
    alert.informativeText = @"Try opening the original image and repeating the action.";
    [alert beginSheetModalForWindow:window completionHandler:nil];
    return;
  }
  NSString *token = ATString(body[@"token"]);
  if (!ATIdentifier(token)) return;
  if ([op isEqual:@"dismiss"]) {
    if ([_token isEqual:token]) [self cancel];
    return;
  }
  NSWindow *window = _view.window;
  if (_token || window.attachedSheet || !window.isVisible || window.isMiniaturized ||
      _view.isHiddenOrHasHiddenAncestor || NSIsEmptyRect(_view.visibleRect)) {
    [_session send:@"respond" tab:_tab body:@{@"token":token}]; return;
  }
  _token = token;
#ifdef ATLAS_ISOLATION_TEST
  if (ATFixtureChoice) {
    NSDictionary *reply = ATFixtureChoice(op,body);
    if (reply) { [self respond:token values:reply]; return; }
  }
#endif
  if ([op isEqual:@"menu"]) {
    NSMenu *menu = [self menu:body[@"items"]];
    _menu = menu;
    NSPoint p = NSMakePoint([body[@"x"] doubleValue],[body[@"y"] doubleValue]);
    // Leave the incoming XPC event before entering AppKit's tracking loop.
    [NSRunLoop.mainRunLoop performBlock:^{
      if (![self->_token isEqual:token] || !self->_view.window) return;
      [menu popUpMenuPositioningItem:nil atLocation:p inView:self->_view];
      [self respond:token values:self->_selected ? @{@"command":self->_selected} : nil];
    }];
  } else if ([op isEqual:@"dialog"]) {
    NSString *kind = ATString(body[@"kind"]);
    BOOL unload = [kind isEqual:@"unload"];
    NSAlert *alert = [NSAlert new];
    alert.messageText = ATString(body[@"origin"]);
    alert.informativeText = ATString(body[@"message"]);
    [alert addButtonWithTitle:unload ? @"Leave page" : @"OK"];
    if (![kind isEqual:@"alert"]) [alert addButtonWithTitle:unload ? @"Stay" : @"Cancel"];
    NSTextField *field = nil;
    if ([kind isEqual:@"prompt"]) {
      field = [[NSTextField alloc] initWithFrame:NSMakeRect(0,0,286,24)];
      field.stringValue = ATString(body[@"value"]);
      alert.accessoryView = field;
      alert.window.initialFirstResponder = field;
    }
    _sheet = alert.window;
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
      [self respond:token values:@{@"accepted":@(result==NSAlertFirstButtonReturn),@"value":field.stringValue ?: @""}];
    }];
  } else if ([op isEqual:@"save"]) {
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.extensionHidden = NO;
    if ([body[@"png"] boolValue]) panel.allowedContentTypes = @[UTTypePNG];
    panel.nameFieldStringValue = ATString(body[@"name"]).lastPathComponent ?: @"Download";
    _sheet = panel;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
      [self respond:token values:result==NSModalResponseOK && panel.URL.path ? @{@"path":panel.URL.path} : nil];
    }];
  } else if ([op isEqual:@"open"]) {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = [body[@"folder"] boolValue];
    panel.canChooseFiles = !panel.canChooseDirectories;
    panel.allowsMultipleSelection = [body[@"multiple"] boolValue];
    _sheet = panel;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse result){
      NSMutableArray *paths = [NSMutableArray array];
      if (result==NSModalResponseOK) for (NSURL *url in panel.URLs) if (url.isFileURL) [paths addObject:url.path];
      [self respond:token values:@{@"paths":paths}];
    }];
  } else [self respond:token values:nil];
}
@end
