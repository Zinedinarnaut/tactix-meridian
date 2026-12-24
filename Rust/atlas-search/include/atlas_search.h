#pragma once
#include <stddef.h>
#include <stdint.h>

// Immutable, in-memory search hints. Rust retains no buffers after the call.
typedef struct { uint64_t bits[4]; } AtlasSearchKey;
AtlasSearchKey atlas_search_key(const uint8_t *text, size_t length);

// Write matching offsets in ascending order. 'output' holds count size_t values.
// SIZE_MAX means the caller should scan normally.
size_t atlas_search_candidates(const AtlasSearchKey *rows, size_t count,
                               const uint8_t *term, size_t length, size_t *output);
