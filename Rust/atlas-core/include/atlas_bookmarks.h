#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct AtlasBookmarkIndex AtlasBookmarkIndex;
// Borrow Swift String hashes for this call only. NULL requests a scan.
AtlasBookmarkIndex *atlas_bookmarks_new(const uint64_t *hashes, size_t count);
// First matching hash, count for a miss, SIZE_MAX for an invalid handle.
// Always verify the URL and scan if the candidate is a collision.
size_t atlas_bookmarks_find(const AtlasBookmarkIndex *index, uint64_t hash);
void atlas_bookmarks_free(AtlasBookmarkIndex *index);
