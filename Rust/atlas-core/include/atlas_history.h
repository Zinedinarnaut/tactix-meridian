#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The Smart History search actor exclusively owns one in-memory snapshot.
// No keys, URLs or file handles are returned. Inputs are borrowed per call.
typedef struct AtlasHistoryIndex AtlasHistoryIndex;
typedef struct {
    size_t offset;
    bool verify_text;
} AtlasHistoryHit;
AtlasHistoryIndex *atlas_history_new(size_t count);
void atlas_history_free(AtlasHistoryIndex *index);
// Non-printable or unsupported text gets a placeholder for Foundation to check.
bool atlas_history_append(AtlasHistoryIndex *index, const uint8_t *text, size_t length);
// NUL-separated folded terms, exact phrases first. SIZE_MAX requests fallback.
// Output must have capacity slots, exactly matching the finished snapshot.
size_t atlas_history_query(const AtlasHistoryIndex *index, const uint8_t *query,
                           size_t length, size_t phrases, AtlasHistoryHit *output,
                           size_t capacity);
