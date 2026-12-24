#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Metadata only. IDs use the 16 bytes of the canonical UUID in network order.
// The host performs payload equality using its native Unicode semantics.
typedef struct {
    uint8_t id[16];
    uint8_t kind;   // 0 bookmark, 1 history, 2 tab
    uint8_t source; // 0 current site/tab, 1 explicit deletion, 2 cached tab
    bool deletion_pending;
    bool previous_live;
    bool payload_equal;
    bool local_device;
    bool observed;
    bool present;
} AtlasSyncRow;

// Buffers are borrowed, disjoint, and valid for count and capacity elements.
// Returns the number of ordered row indices written or SIZE_MAX on error.
size_t atlas_sync_plan_mutations(const AtlasSyncRow *rows, size_t count,
                                 size_t *indices, size_t capacity);
