#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Rows consume consecutive UTF-8 URL and title bytes. A null selection means
// no selected tab. All input is borrowed for the duration of the call only.
typedef struct {
    uint8_t id[16];
    size_t url_len;
    size_t title_len;
    uint8_t pinned;
} AtlasSavedTab;

typedef struct {
    const uint8_t *data;
    size_t len;
} AtlasSessionBytes;

// Null data signals rejected input. Return each non-null buffer exactly once.
AtlasSessionBytes atlas_session_encode(const AtlasSavedTab *tabs, size_t count,
                                       const uint8_t *text, size_t text_len,
                                       const uint8_t *selection);
void atlas_session_release(AtlasSessionBytes bytes);

// Only browser-session.ctvault may be replaced. Arguments and status match
// atlas_dot_commit. Identical ciphertext verifies the file without replacing it.
int32_t atlas_session_commit(const uint8_t *directory, size_t directory_len,
                             const uint8_t *expected, size_t expected_len,
                             const uint8_t *payload, size_t payload_len);
#ifdef __cplusplus
}
#endif
