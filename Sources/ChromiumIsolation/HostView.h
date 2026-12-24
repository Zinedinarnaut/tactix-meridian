#pragma once
#import "ChromiumBridge.h"
#import "Wire.h"

// Host-only adapter. The NCChromiumView in this process owns the real CEF
// browser. It is never inserted into a client window.
@interface ATViewport : NSObject
- (instancetype)initWithPeer:(xpc_connection_t)peer identifier:(NSString *)identifier;
@property(nonatomic,readonly) NSString *identifier;
@property(nonatomic,readonly) CGFloat scale;
@property(nonatomic,readonly) NSString *documentID;
- (void)beginDocument;
- (void)saveImage:(NSData *)image;
- (BOOL)completeImageSave:(NSDictionary *)response;
@property(nonatomic,readonly) NSPoint screenOrigin;
@property(nonatomic,readonly) NSSize screenSize;
@property(nonatomic,readonly) BOOL hidden;
@property(nonatomic) BOOL needsRepaint;
@property(nonatomic) BOOL needsPopupRepaint;
@property(nonatomic) BOOL focused;
@property(nonatomic,readonly) BOOL accelerated;
@property(nonatomic,readonly) int frameRate;
- (void)update:(NSDictionary *)geometry;
- (void)send:(NSString *)operation body:(NSDictionary *)body;
- (void)paint:(const void *)bytes source:(IOSurfaceRef)source width:(size_t)width height:(size_t)height popup:(BOOL)popup;
- (void)acknowledge:(uint64_t)number;
- (void)showPopup:(BOOL)visible;
- (void)popupRect:(NSRect)rect;
- (void)cancel;
@end

@interface NCChromiumView (ATBrowserHost)
@property(nonatomic,strong) ATViewport *atViewport;
- (void)atStartBrowser;
- (void)atUpdateGeometry:(NSDictionary *)geometry;
- (void)atRequestRepaint;
- (void)atInput:(NSDictionary *)event;
- (void)atRespond:(NSDictionary *)response;
@end
