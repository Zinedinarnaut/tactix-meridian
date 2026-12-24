#import "HostView.h"
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <CoreVideo/CoreVideo.h>
#include <algorithm>

@implementation NCChromiumView (ATViewportStorage)
- (ATViewport *)atViewport { return objc_getAssociatedObject(self, @selector(atViewport)); }
- (void)setAtViewport:(ATViewport *)viewport {
  objc_setAssociatedObject(self, @selector(atViewport), viewport, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@end

static id<MTLCommandQueue> ATQueue() {
  static id<MTLCommandQueue> queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
    queue.label = @"Meridian host surface transfer";
  });
  return queue;
}

static BOOL ATCopySurface(IOSurfaceRef source, IOSurfaceRef target, size_t w, size_t h) {
  // CEF owns source *only* for this callback. Never export its pooled surface,
  // even if retaining an IOSurfaceRef appears to work for a few frames.
  id<MTLCommandQueue> queue = ATQueue();
  MTLPixelFormat format = IOSurfaceGetPixelFormat(source) == kCVPixelFormatType_32RGBA
      ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatBGRA8Unorm;
  auto texture = ^id<MTLTexture>(IOSurfaceRef surface) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
        width:IOSurfaceGetWidth(surface) height:IOSurfaceGetHeight(surface) mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    return [queue.device newTextureWithDescriptor:d iosurface:surface plane:0];
  };
  id<MTLTexture> origin = texture(source), destination = texture(target);
  if (!origin || !destination) return NO;
  id<MTLCommandBuffer> command = [queue commandBuffer];
  id<MTLBlitCommandEncoder> copy = [command blitCommandEncoder];
  if (!copy) return NO;
  [copy copyFromTexture:origin sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
              sourceSize:MTLSizeMake(w,h,1) toTexture:destination destinationSlice:0
         destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
  [copy endEncoding];
  [command commit];
  // This fence is confined to the host. The Atlas UI never waits for CEF.
  [command waitUntilCompleted];
  return command.status == MTLCommandBufferStatusCompleted;
}

static BOOL ATCopyRows(const void *source, size_t stride, IOSurfaceRef target, size_t w, size_t h) {
  if (!source || stride < w * 4 || IOSurfaceLock(target, 0, nullptr) != kIOReturnSuccess) return NO;
  auto *dest = (uint8_t *)IOSurfaceGetBaseAddress(target);
  const size_t destStride = IOSurfaceGetBytesPerRow(target);
  for (size_t y = 0; y < h; ++y)
    memcpy(dest + y * destStride, (const uint8_t *)source + y * stride, w * 4);
  IOSurfaceUnlock(target, 0, nullptr);
  return YES;
}

@implementation ATViewport {
  xpc_connection_t _peer;
  NSMutableDictionary<NSNumber *, id> *_outstanding;
  NSMutableArray *_available;
  uint64_t _sequence;
  BOOL _trimScheduled;
  NSRect _popup;
  NSString *_imageID;
  NSData *_pendingImage;
}
- (instancetype)initWithPeer:(xpc_connection_t)peer identifier:(NSString *)identifier {
  if ((self = [super init])) {
    _identifier = [identifier copy];
    _peer = peer;
    _scale = 1;
    _frameRate = 60;
    _documentID = NSUUID.UUID.UUIDString;
    _screenSize = NSMakeSize(1440, 900);
    _outstanding = [NSMutableDictionary dictionary];
    _available = [NSMutableArray array];
    _accelerated = [NSUserDefaults.standardUserDefaults boolForKey:@"Atlas.hardwareAcceleration"] && ATQueue() != nil;
  }
  return self;
}
- (void)beginDocument {
  _documentID = NSUUID.UUID.UUIDString;
}
- (void)saveImage:(NSData *)image {
  if (_hidden || _imageID || !image.length) return;
  // Blob/data URLs never leave Chromium. Only a token and suggested name
  // travel to the native save sheet, even for very large inline images.
  _pendingImage = image;
  _imageID = NSUUID.UUID.UUIDString;
  [self send:@"save" body:@{@"token":_imageID,@"name":@"Image.png",@"png":@YES}];
}
- (BOOL)completeImageSave:(NSDictionary *)response {
  if (!_imageID || ![_imageID isEqual:response[@"token"]]) return NO;
  NSString *path = ATString(response[@"path"]);
  NSData *image = _pendingImage;
  _imageID = nil;
  _pendingImage = nil;
  if (!path.isAbsolutePath) return YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
    if (![path.pathExtension.lowercaseString isEqual:@"png"] ||
        ![image writeToFile:path options:NSDataWritingAtomic error:nil]) {
      dispatch_async(dispatch_get_main_queue(),^{ [self send:@"imageError" body:nil]; });
    }
  });
  return YES;
}
- (void)update:(NSDictionary *)geometry {
  if (!geometry) return;
  // Software paint copies full frames. Only the Metal path opts into ProMotion.
  int requested = [geometry[@"frameRate"] intValue];
  if (requested > 0) _frameRate = _accelerated ? std::clamp(requested, 24, 120) : 60;
  _scale = std::clamp([geometry[@"scale"] doubleValue], 1., 3.);
  _screenOrigin = NSMakePoint([geometry[@"x"] doubleValue], [geometry[@"y"] doubleValue]);
  _screenSize = NSMakeSize(MAX(1, [geometry[@"screenWidth"] intValue]), MAX(1, [geometry[@"screenHeight"] intValue]));
  _hidden = [geometry[@"hidden"] boolValue];
  _focused = !_hidden && [geometry[@"focus"] boolValue];
  if (_hidden) {
    [_available removeAllObjects];
    _needsRepaint = _needsPopupRepaint = NO;
  }
}
- (void)send:(NSString *)operation body:(NSDictionary *)body {
  ATSend(_peer, operation, _identifier, body);
}
- (void)showPopup:(BOOL)visible {
  if (!visible) { _needsPopupRepaint = NO; _popup = NSZeroRect; [self send:@"hidePopup" body:nil]; }
}
- (void)popupRect:(NSRect)rect { _popup = rect; }
- (void)cancel {
  _peer = nil;
  _pendingImage = nil; _imageID = nil;
  [_available removeAllObjects];
  [_outstanding removeAllObjects];
}
- (void)acknowledge:(uint64_t)number {
  id buffer = _outstanding[@(number)];
  // Keep one reusable transfer buffer. In-flight frames stay owned until acknowledged.
  if (buffer && !_hidden && !_available.count) [_available addObject:buffer];
  [_outstanding removeObjectForKey:@(number)];
  if (!_outstanding.count && _available.count) [self trimWhenIdle];
}
- (void)trimWhenIdle {
  // This is a spare transfer surface, never the displayed frame. Keep reusing it
  // while scrolling, then return the allocation after a second without a paint.
  if (_trimScheduled) return;
  _trimScheduled = YES;
  const uint64_t last = _sequence;
  __weak ATViewport *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    ATViewport *view = weakSelf;
    if (!view) return;
    view->_trimScheduled = NO;
    if (!view->_available.count || view->_outstanding.count) return;
    if (last == view->_sequence) [view->_available removeAllObjects];
    else [view trimWhenIdle];
  });
}
- (id)takeSurface:(size_t)w height:(size_t)h format:(uint32_t)format {
  while (_available.count) {
    id object = _available.lastObject;
    [_available removeLastObject];
    IOSurfaceRef candidate = (__bridge IOSurfaceRef)object;
    if (IOSurfaceGetWidth(candidate) == w && IOSurfaceGetHeight(candidate) == h &&
        IOSurfaceGetPixelFormat(candidate) == format) return object;
  }
  NSDictionary *properties = @{(id)kIOSurfaceWidth:@(w), (id)kIOSurfaceHeight:@(h),
      (id)kIOSurfaceBytesPerElement:@4, (id)kIOSurfacePixelFormat:@(format),
      (id)kIOSurfaceBytesPerRow:@(IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, w * 4))};
  return CFBridgingRelease(IOSurfaceCreate((__bridge CFDictionaryRef)properties));
}
- (void)paint:(const void *)bytes source:(IOSurfaceRef)source width:(size_t)w height:(size_t)h popup:(BOOL)popup {
  if (!_peer || _hidden || !ATDimensions(w,h) || (popup && NSIsEmptyRect(_popup))) return;
  if (_outstanding.count >= 3) {
    if (popup) _needsPopupRepaint = YES; else _needsRepaint = YES;
    return;
  }
  if (source && (IOSurfaceGetWidth(source) < w || IOSurfaceGetHeight(source) < h ||
                 IOSurfaceGetBytesPerElement(source) != 4)) return;
  uint32_t format = source && IOSurfaceGetPixelFormat(source) == kCVPixelFormatType_32RGBA
      ? kCVPixelFormatType_32RGBA : kCVPixelFormatType_32BGRA;
  id owned = [self takeSurface:w height:h format:format];
  if (!owned) return;
  IOSurfaceRef output = (__bridge IOSurfaceRef)owned;
  BOOL metal = source && ATCopySurface(source, output, w, h);
  if (!metal) {
    BOOL copied = NO;
    if (source) {
      if (IOSurfaceLock(source, kIOSurfaceLockReadOnly, nullptr) == kIOReturnSuccess) {
        copied = ATCopyRows(IOSurfaceGetBaseAddress(source), IOSurfaceGetBytesPerRow(source), output, w, h);
        IOSurfaceUnlock(source, kIOSurfaceLockReadOnly, nullptr);
      }
    } else copied = ATCopyRows(bytes, w * 4, output, w, h);
    if (!copied) return;
  }
  uint64_t number = ++_sequence;
  auto message = ATMessage(@"frame", _identifier, nil);
  xpc_dictionary_set_uint64(message, "sequence", number);
  xpc_dictionary_set_bool(message, "metal", metal);
  xpc_dictionary_set_bool(message, "popup", popup);
  if (popup) {
    xpc_dictionary_set_int64(message, "x", NSMinX(_popup));
    xpc_dictionary_set_int64(message, "y", NSMinY(_popup));
    xpc_dictionary_set_int64(message, "w", NSWidth(_popup));
    xpc_dictionary_set_int64(message, "h", NSHeight(_popup));
  }
  xpc_dictionary_set_value(message, "surface", IOSurfaceCreateXPCObject(output));
  _outstanding[@(number)] = owned;
  xpc_connection_send_message(_peer, message);
}
@end
