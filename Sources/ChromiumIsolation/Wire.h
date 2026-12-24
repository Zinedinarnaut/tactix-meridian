// Only these bounded property-list messages and private IOSurface rights cross
// the process boundary. No NSCoding, selectors, browser handles or URL listener.
#pragma once
#import <Foundation/Foundation.h>
#import <xpc/xpc.h>
#import <IOSurface/IOSurface.h>

static constexpr int64_t ATProtocolVersion = 1;
static constexpr size_t ATMaxPayload = 8 * 1024 * 1024;
static constexpr size_t ATMaxPixels = 16 * 1024 * 1024;

static inline BOOL ATDimensions(size_t w, size_t h) {
  return w && h && w <= 8192 && h <= 8192 && w * h <= ATMaxPixels;
}
static inline NSString *ATString(id value) {
  return [value isKindOfClass:NSString.class] ? value : @"";
}
static inline BOOL ATIdentifier(NSString *identifier) {
  return identifier.length == 36 && [[NSUUID alloc] initWithUUIDString:identifier] != nil;
}
static inline NSString *ATKey(xpc_object_t message, const char *key) {
  const char *value = xpc_dictionary_get_string(message, key);
  if (!value || strlen(value) > 80) return @"";
  return [NSString stringWithUTF8String:value] ?: @"";
}
static inline NSDictionary *ATPayload(xpc_object_t message) {
  if (xpc_get_type(message) != XPC_TYPE_DICTIONARY ||
      xpc_dictionary_get_int64(message, "version") != ATProtocolVersion) return nil;
  size_t size = 0;
  const void *data = xpc_dictionary_get_data(message, "payload", &size);
  if (!data) return @{};
  if (size > ATMaxPayload) return nil;
  id value = [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:data length:size]
                      options:NSPropertyListImmutable format:nil error:nil];
  return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
static inline xpc_object_t ATMessage(NSString *op, NSString *tab, NSDictionary *body) {
  xpc_object_t message = xpc_dictionary_create_empty();
  xpc_dictionary_set_int64(message, "version", ATProtocolVersion);
  xpc_dictionary_set_string(message, "operation", op.UTF8String);
  if (tab.length) xpc_dictionary_set_string(message, "tab", tab.UTF8String);
  if (body.count) {
    NSData *payload = [NSPropertyListSerialization dataWithPropertyList:body
                        format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!payload || payload.length > ATMaxPayload) return nil;
    xpc_dictionary_set_data(message, "payload", payload.bytes, payload.length);
  }
  return message;
}
static inline BOOL ATSend(xpc_connection_t peer, NSString *op, NSString *tab, NSDictionary *body) {
  if (!peer) return NO;
  xpc_object_t message = ATMessage(op, tab, body);
  if (!message) return NO;
  xpc_connection_send_message(peer, message);
  return YES;
}

#import <Security/Security.h>
// Bind both ends to the designated requirement of the other executable
// inside this signed application. This also works with a local ad-hoc build
// where the requirement is the exact code hash instead of a developer team.
static inline BOOL ATRequirePeer(xpc_connection_t peer, NSURL *bundle) {
  if (!peer || !bundle.isFileURL) return NO;
  SecStaticCodeRef code = nullptr;
  SecRequirementRef requirement = nullptr;
  CFStringRef text = nullptr;
  BOOL ok = SecStaticCodeCreateWithPath((__bridge CFURLRef)bundle, kSecCSDefaultFlags, &code) == errSecSuccess &&
      SecCodeCopyDesignatedRequirement(code, kSecCSDefaultFlags, &requirement) == errSecSuccess &&
      SecRequirementCopyString(requirement, kSecCSDefaultFlags, &text) == errSecSuccess &&
      xpc_connection_set_peer_code_signing_requirement(peer, ((__bridge NSString *)text).UTF8String) == 0;
  if (text) CFRelease(text);
  if (requirement) CFRelease(requirement);
  if (code) CFRelease(code);
  return ok;
}
