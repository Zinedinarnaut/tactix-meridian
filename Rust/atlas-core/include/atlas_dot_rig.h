#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct {
    const uint8_t *data;
    size_t len;
} AtlasDotRigText;

// Synchronous, credential-free request encoding. Borrowed UTF-8 spans are
// valid through return. Provide both previous messages or neither. Effort
// is 0 for quick chat, 1/2/3 for low/medium/high. The output must be a
// distinct writable buffer. Returns a JSON byte count or 0 on failure.
enum { ATLAS_DOT_RIG_CAPACITY = 48 * 1024 };
size_t atlas_dot_rig_encode(AtlasDotRigText system, AtlasDotRigText prompt,
                            AtlasDotRigText previous_user, AtlasDotRigText previous_assistant,
                            uint8_t effort, size_t tokens, uint8_t *out, size_t capacity);
