#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// One exclusively owned index per browser window. No paths or URLs leave Swift.
typedef struct AtlasDownloads AtlasDownloads;
AtlasDownloads *atlas_downloads_new(void);
void atlas_downloads_free(AtlasDownloads *index);

// Rows are numbered from oldest to newest. A result equal to the original
// count is a new transfer. SIZE_MAX means rebuild from the native list.
size_t atlas_downloads_upsert(AtlasDownloads *index, size_t count, int64_t id,
                              bool complete, bool canceled, bool interrupted,
                              size_t *active_count);

// Active offsets, newest first. Returns SIZE_MAX on a capacity mismatch.
size_t atlas_downloads_active(const AtlasDownloads *index, size_t *offsets,
                             size_t capacity);
