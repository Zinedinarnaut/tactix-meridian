#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// NSApplication subclass required by Chromium's native event loop.
@interface NCApplication : NSApplication
@end

@interface NCChromiumRuntime : NSObject
/// Launch-time loopback port, forwarded to each new authenticated service.
/// Zero means ordinary networking. One keeps a failed tunnel closed.
+ (void)configureMeshPort:(uint16_t)port NS_SWIFT_NAME(configureMesh(port:));
+ (BOOL)start;
+ (void)shutdown;
/// Main-thread asynchronous termination. YES means all native browsers closed,
/// cookie stores flushed, and CEF shut down. Coalesces concurrent requests.
+ (void)shutdownWithCompletion:(void (^)(BOOL clean))completion NS_SWIFT_NAME(shutdown(completion:));
+ (NSString *)engineVersion;
+ (BOOL)isStarted;
/// Embedded CEF browsers still awaiting OnBeforeClose, not OS processes.
+ (NSInteger)liveBrowserCount;
/// Legacy Chromium-window fixture for the engine smoke harness only.
/// Atlas uses NCExtensionsView in the selected normal profile's trusted tab.
+ (BOOL)openExtensionsWithProfileIdentifier:(NSString *)profileIdentifier NS_SWIFT_NAME(openExtensions(profileIdentifier:));
@end

/// A native Atlas extensions page backed by this normal profile's Chromium
/// manager. There is no facility to load arbitrary URLs or evaluate page code.
@interface NCExtensionsView : NSView
- (instancetype)initWithFrame:(NSRect)frame profileIdentifier:(NSString *)profileIdentifier NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(NSRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
/// Snapshot keys are items, inDeveloperMode and canLoadUnpacked.
@property(nonatomic, copy, nullable) void (^onUpdate)(NSDictionary<NSString *,id> * _Nullable snapshot, NSString * _Nullable error);
- (void)refreshExtensions;
- (void)setDeveloperMode:(BOOL)enabled;
- (void)loadUnpacked;
- (void)setExtensionEnabled:(BOOL)enabled identifier:(NSString *)identifier NS_SWIFT_NAME(setExtensionEnabled(_:identifier:));
- (void)removeExtension:(NSString *)identifier NS_SWIFT_NAME(removeExtension(_:));
- (void)reloadExtension:(NSString *)identifier NS_SWIFT_NAME(reloadExtension(_:));
- (void)close;
@end

@class NCChromiumView;
@protocol NCChromiumViewDelegate <NSObject>
@optional
- (void)chromiumViewDidUpdateState:(NCChromiumView *)view;
/// User-initiated pointer activation of a mounted page, before forwarding to CEF.
- (void)chromiumViewDidPress:(NCChromiumView *)view;
/// An interrupted service is distinct from a navigation finishing.
- (void)chromiumViewHostDidDisconnect:(NCChromiumView *)view;
- (void)chromiumView:(NCChromiumView *)view didRequestNewTab:(NSString *)url;
/// A real Chromium popup retaining its opener and originating request context.
- (void)chromiumView:(NCChromiumView *)view didCreatePopup:(NCChromiumView *)popup;
- (void)chromiumViewDidClosePopup:(NCChromiumView *)popup;
- (void)chromiumView:(NCChromiumView *)view didFailLoad:(NSString *)message;
- (void)chromiumView:(NCChromiumView *)view didUpdateDownload:(NSDictionary<NSString *, id> *)download;
- (void)chromiumView:(NCChromiumView *)view didFindMatches:(NSInteger)count activeMatch:(NSInteger)active;
- (void)chromiumView:(NCChromiumView *)view didRequestAssistance:(NSString *)selectedText editable:(BOOL)editable;
@end

/// AppKit container for a real Chromium/Blink tab. Create on the main thread.
@interface NCChromiumView : NSView
@property(nonatomic, weak, nullable) id<NCChromiumViewDelegate> delegate;
@property(nonatomic, readonly, copy) NSString *pageURL;
@property(nonatomic, readonly, copy) NSString *pageTitle;
@property(nonatomic, readonly) BOOL isLoading;
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;
@property(nonatomic, readonly) double estimatedProgress;
@property(nonatomic, readonly) BOOL browserReady;
@property(nonatomic, readonly) BOOL resourceSleepClosing;
@property(nonatomic) double zoomLevel;
/// Mutes this browser's playback only. Also applies after asynchronous creation.
@property(nonatomic) BOOL audioMuted;
@property(nonatomic, readonly) BOOL privateBrowsing;
/// Empty identifies the unchanged legacy profile; otherwise a canonical UUID.
@property(nonatomic, readonly, copy) NSString *profileIdentifier;
/// Actual CEF cache path after creation; empty for an ephemeral/private context.
@property(nonatomic, readonly, copy) NSString *profileCachePath;
/// Current visible navigation entry, never inferred from the address text.
/// url/status are strings; optional subject/issuer strings and validity NSDates.
/// hasCertificate/certificateValid/certStatus/contentStatus are NSNumber values.
@property(nonatomic, readonly, copy) NSDictionary<NSString *, id> *siteSecurityInfo;
/// Count only; no cookie names or values leave Chromium. Counts cookies that
/// apply to the captured current HTTP(S) URL, including HttpOnly cookies.
- (void)getSiteCookieCount:(void (^)(NSInteger count, NSError * _Nullable error))completion NS_SWIFT_NAME(getSiteCookieCount(completion:));
/// Legacy engine smoke entry. Always returns NO in production or private browsing.
- (BOOL)openExtensionsManager;
/// Opens the current committed HTTPS page in a scoped Chromium window that
/// can present the website's native security-key or phone passkey prompt.
/// Only available from a visible, secure, fully loaded normal-profile tab.
- (BOOL)openWebsiteAuthenticationWindow;
/// "ask", "rewrite", or "spell" for the most recent assistance context-menu action.
@property(nonatomic, readonly, copy) NSString *assistanceRequestKind;
- (instancetype)initWithFrame:(NSRect)frame privateBrowsing:(BOOL)privateBrowsing profileIdentifier:(NSString *)profileIdentifier NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(NSRect)frame privateBrowsing:(BOOL)privateBrowsing;
- (instancetype)initWithFrame:(NSRect)frame;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stop;
/// Only in-flight downloads originating in this tab can be controlled.
- (BOOL)cancelDownload:(NSInteger)identifier NS_SWIFT_NAME(cancelDownload(_:));
- (BOOL)pauseDownload:(NSInteger)identifier NS_SWIFT_NAME(pauseDownload(_:));
- (BOOL)resumeDownload:(NSInteger)identifier NS_SWIFT_NAME(resumeDownload(_:));
- (void)find:(NSString *)text forward:(BOOL)forward;
- (void)stopFinding;
- (void)focusPage;
- (void)getPageText:(void (^)(NSString *text))completion;
/// Chromium's visible page only. Requested from the foreground clipping sheet.
- (void)captureClipImage:(void (^)(NSData * _Nullable image, NSError * _Nullable error))completion;
/// One visible viewport for Dot. The host checks for sensitive fields in an
/// isolated renderer context before and after capture, failing closed.
- (void)captureVisualImage:(void (^)(NSData * _Nullable image, NSError * _Nullable error))completion;
- (void)executeJavaScript:(NSString *)script;
/// Replaces the editor selection captured before opening the assistance menu.
- (void)replaceSelection:(NSString *)text;
/// Returns the JSON-serializable value of the expression (or an NSError).
- (void)evaluateJavaScript:(NSString *)expression completion:(void (^)(id _Nullable value, NSError * _Nullable error))completion;
/// Returns activity flags and a short-lived opaque inspection token; never form text.
- (void)inspectResourceSafety:(void (^)(NSDictionary<NSString *, id> *snapshot, NSError * _Nullable error))completion;
/// Rechecks the inspection, then closes without forcing beforeunload. YES means
/// Chromium acknowledged OnBeforeClose; NO keeps the existing view usable.
- (void)requestResourceSleep:(NSString *)inspectionToken completion:(void (^)(BOOL closed))completion;
/// Eligibility is called synchronously on the main thread immediately before
/// native close, so selection, activity and preference changes can cancel it.
- (void)requestResourceSleep:(NSString *)inspectionToken ifStillEligible:(BOOL (^)(void))eligibility completion:(void (^)(BOOL closed))completion;
/// Cancels a check before close starts. An already closing browser still reports
/// its actual close acknowledgement so the caller can recreate a selected tab.
- (void)cancelResourceSleep;
- (void)showDeveloperTools;
- (void)printPage;
/// Close a tab permanently; do not call while just switching tabs.
- (void)close;
@end

NS_ASSUME_NONNULL_END
