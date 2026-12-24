#ifndef ATLAS_SHIELDS_H
#define ATLAS_SHIELDS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AtlasShields AtlasShields;
typedef struct {
    const char *data;
    size_t len;
} AtlasShieldBytes;

// All inputs are borrowed UTF-8 byte spans. An empty span may have a null
// pointer. Each vetted filter list must be nonempty and at most 16 MiB.
// Returns null on invalid input or engine failure. No borrowed bytes escape.
AtlasShields *atlas_shields_new(AtlasShieldBytes easylist, AtlasShieldBytes privacy);

// Both lookups are thread safe. Keep the engine alive until all lookups finish.
// URL and source are capped at 256 KiB each. For a top-level request pass the
// same URL as source. An empty source counts as an unknown third party.
// Types: image, script, stylesheet, xhr, sub_frame, document, media, font,
// object, ping, websocket, csp_report, other. Pass the actual HTTP method.
// Returns 1 to block, 0 to allow, -1 for invalid input or an engine error.
int32_t atlas_shields_check(const AtlasShields *engine,
                           AtlasShieldBytes url, AtlasShieldBytes source,
                           AtlasShieldBytes type, AtlasShieldBytes method);

// Schemeful site comparison using the embedded public suffix list. Returns
// 1 for a different site, 0 for the same site, -1 on malformed input.
// ws and wss share sites with http and https respectively.
int32_t atlas_shields_cross_site(AtlasShieldBytes url, AtlasShieldBytes top);

// Writes whole CSS rules as UTF-8 text, without a terminating NUL. Return value
// is the byte count written, 0 if empty or invalid. Use a 512 KiB buffer for
// the bundled lists. Smaller buffers may yield fewer rules. Both class and ID
// inputs are optional whitespace-separated DOM tokens without their . or #.
// If both are empty, include pre-indexed generic rules. Pass the result as
// stylesheet text (never concatenate it into a script or HTML string).
size_t atlas_shields_css(const AtlasShields *engine, AtlasShieldBytes url,
                         AtlasShieldBytes classes, AtlasShieldBytes ids,
                         char *out, size_t capacity);

// Pass null or the handle returned by atlas_shields_new, exactly once.
void atlas_shields_free(AtlasShields *engine);

#ifdef __cplusplus
}
#endif
#endif
