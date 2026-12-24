#import "Presentation.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreVideo/CoreVideo.h>

// The only cross-process resource in this file is a read-only-by-contract
// IOSurface right. Drop/ack malformed, detached and superseded frames as well.
static id<MTLCommandQueue> ATPresentationQueue() {
  static id<MTLCommandQueue> queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
    queue.label = @"Meridian tab presentation";
  });
  return queue;
}
static dispatch_queue_t ATFrameQueue() {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("atlas.tab.presentation",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));
  });
  return queue;
}
static BOOL ATValidFrame(IOSurfaceRef surface) {
  if (!surface) return NO;
  size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
  size_t stride = IOSurfaceGetBytesPerRow(surface);
  OSType format = IOSurfaceGetPixelFormat(surface);
  return ATDimensions(w,h) && IOSurfaceGetBytesPerElement(surface)==4 &&
      (format==kCVPixelFormatType_32BGRA || format==kCVPixelFormatType_32RGBA) &&
      stride >= 4*w && stride <= 65536 && stride*h <= IOSurfaceGetAllocSize(surface);
}
static CGImageRef ATImageCopy(IOSurfaceRef surface) CF_RETURNS_RETAINED {
  size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
  size_t stride = IOSurfaceGetBytesPerRow(surface);
  if (IOSurfaceLock(surface,kIOSurfaceLockReadOnly,nullptr)!=kIOReturnSuccess) return nil;
  // CALayer consumes its contents asynchronously. Never back a CGImage with
  // the pooled memory that we are about to release to the browser.
  CFDataRef data = CFDataCreate(nullptr,(const UInt8 *)IOSurfaceGetBaseAddress(surface),stride*h);
  IOSurfaceUnlock(surface,kIOSurfaceLockReadOnly,nullptr);
  if (!data) return nil;
  CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGBitmapInfo layout = IOSurfaceGetPixelFormat(surface)==kCVPixelFormatType_32BGRA
      ? (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst
      : (CGBitmapInfo)kCGBitmapByteOrder32Big | (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
  CGImageRef result = CGImageCreate(w,h,8,32,stride,space,layout,provider,nullptr,false,kCGRenderingIntentDefault);
  CGColorSpaceRelease(space); CGDataProviderRelease(provider); CFRelease(data);
  return result;
}
#ifdef ATLAS_ISOLATION_TEST
// Read back a single pixel from the finished drawable in test bundles only.
// The test page is generated locally. Production builds do no pixel readback.
static void ATTestPresent(uint32_t pixel, BOOL metal, size_t width, size_t height) {
  dispatch_async(dispatch_get_main_queue(),^{
    [NSNotificationCenter.defaultCenter postNotificationName:@"ATTestPresent" object:nil
        userInfo:@{@"metal":@(metal),@"pixel":@(pixel),@"w":@(width),@"h":@(height)}];
  });
}
#endif
@interface ATFramePlane : NSObject
@property(nonatomic,strong) CALayer *container;
@property(nonatomic,strong) CAMetalLayer *metal;
@property(nonatomic) NSUInteger epoch;
@property(nonatomic) uint64_t displayed;
@property(nonatomic) BOOL fallback;
@end

@implementation ATFramePlane
- (instancetype)initWithParent:(CALayer *)parent {
  if ((self = [super init])) {
    _container = [CALayer layer];
    _container.hidden = YES;
    _container.masksToBounds = YES;
    [parent addSublayer:_container];
  }
  return self;
}
- (void)clear {
  ++_epoch;
  _displayed = 0;
  [_metal removeFromSuperlayer];
  _metal = nil;
  _container.contents = nil;
  _container.hidden = YES;
}
- (void)size:(CGRect)bounds {
  _container.frame = bounds;
  if (_metal) _metal.frame = _container.bounds;
}
- (void)present:(id)owned sequence:(uint64_t)sequence gpu:(BOOL)gpu completion:(void (^)(void))completion {
  IOSurfaceRef surface = (__bridge IOSurfaceRef)owned;
  const size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface);
  const NSUInteger epoch = _epoch;
  BOOL accelerated = gpu && !_fallback && IOSurfaceGetPixelFormat(surface)==kCVPixelFormatType_32BGRA && ATPresentationQueue();
  if (accelerated && !_metal) {
    _metal = [CAMetalLayer layer];
    _metal.device = ATPresentationQueue().device;
    _metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metal.framebufferOnly = NO;
    _metal.opaque = YES;
    _metal.frame = _container.bounds;
    _metal.allowsNextDrawableTimeout = YES;
    _metal.maximumDrawableCount = 2;
    [_container addSublayer:_metal];
  }
  if (accelerated && !CGSizeEqualToSize(_metal.drawableSize,CGSizeMake(w,h))) _metal.drawableSize = CGSizeMake(w,h);
  CAMetalLayer *layer = accelerated ? _metal : nil;
  _container.hidden = NO;
  dispatch_async(ATFrameQueue(),^{
    @autoreleasepool {
      IOSurfaceRef ref = (__bridge IOSurfaceRef)owned;
      if (layer) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
            width:w height:h mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> source = [layer.device newTextureWithDescriptor:d iosurface:ref plane:0];
        id<CAMetalDrawable> drawable = source ? [layer nextDrawable] : nil;
        if (drawable && (drawable.texture.width!=w || drawable.texture.height!=h)) { completion(); return; }
        id<MTLCommandBuffer> command = drawable ? [ATPresentationQueue() commandBuffer] : nil;
        id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
        if (blit) {
          [blit copyFromTexture:source toTexture:drawable.texture];
#ifdef ATLAS_ISOLATION_TEST
          id<MTLBuffer> pixel = [layer.device newBufferWithLength:256 options:MTLResourceStorageModeShared];
          [blit copyFromTexture:drawable.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                     sourceSize:MTLSizeMake(1,1,1) toBuffer:pixel destinationOffset:0
             destinationBytesPerRow:256 destinationBytesPerImage:256];
#endif
          [blit endEncoding];
          [command presentDrawable:drawable];
          [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            // Keep the received right alive through the final Metal read.
            (void)owned;
#ifdef ATLAS_ISOLATION_TEST
            if (completed.status == MTLCommandBufferStatusCompleted) ATTestPresent(*(uint32_t *)pixel.contents,YES,w,h);
#endif
            if (completed.status != MTLCommandBufferStatusCompleted) {
              dispatch_async(dispatch_get_main_queue(),^{ if (self.epoch == epoch) self.fallback = YES; });
            }
            completion();
          }];
          [command commit];
          return;
        }
      }
      id bitmap = CFBridgingRelease(ATImageCopy(ref));
      dispatch_async(dispatch_get_main_queue(),^{
        if (self.epoch != epoch || sequence <= self.displayed || !bitmap) return;
        self.displayed = sequence;
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        if (layer) self.fallback = YES;
        [self.metal removeFromSuperlayer]; self.metal = nil;
        self.container.contents = bitmap;
#ifdef ATLAS_ISOLATION_TEST
        CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider((__bridge CGImageRef)bitmap));
        if (data) { ATTestPresent(*(const uint32_t *)CFDataGetBytePtr(data),NO,w,h); CFRelease(data); }
#endif
        [CATransaction commit];
      });
      completion();
    }
  });
}
@end

@implementation ATFramePresenter {
  ATFramePlane *_page, *_popup;
}
- (instancetype)initWithParent:(CALayer *)parent {
  if ((self = [super init])) {
    _page = [[ATFramePlane alloc] initWithParent:parent];
    _popup = [[ATFramePlane alloc] initWithParent:parent];
    [self layout:parent.bounds];
  }
  return self;
}
- (void)layout:(CGRect)bounds {
  [CATransaction begin]; [CATransaction setDisableActions:YES];
  [_page size:bounds];
  [CATransaction commit];
}
- (void)consume:(xpc_object_t)message completion:(void (^)(void))completion {
  xpc_object_t handle = xpc_dictionary_get_value(message,"surface");
  if (!handle) { completion(); return; }
  id owned = CFBridgingRelease(IOSurfaceLookupFromXPCObject(handle));
  if (!owned || !ATValidFrame((__bridge IOSurfaceRef)owned)) { completion(); return; }
  BOOL popup = xpc_dictionary_get_bool(message,"popup");
  [CATransaction begin]; [CATransaction setDisableActions:YES];
  if (popup) {
    [_popup size:CGRectMake(xpc_dictionary_get_int64(message,"x"),xpc_dictionary_get_int64(message,"y"),
                            xpc_dictionary_get_int64(message,"w"),xpc_dictionary_get_int64(message,"h"))];
  }
  ATFramePlane *plane = popup ? _popup : _page;
  [plane present:owned sequence:xpc_dictionary_get_uint64(message,"sequence")
             gpu:xpc_dictionary_get_bool(message,"metal") completion:completion];
  [CATransaction commit];
}
- (void)hidePopup { [_popup clear]; }
- (void)reset { [_page clear]; [_popup clear]; }
@end
