#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t id[16];
    double seconds;
    uint8_t removed;
} AtlasVisitRow;

// Rows are the current visits followed by changes in feed order. The first
// saved_count rows are never tombstones. Returns offsets into rows in display
// order, or SIZE_MAX for invalid inputs. All buffers are borrowed for this call.
size_t atlas_merge_visits(const AtlasVisitRow *rows, size_t count, size_t saved_count,
                          size_t *output, size_t capacity);
