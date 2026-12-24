#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// One exclusive owner per response. Do not use a stream from concurrent tasks.
typedef struct AtlasDotStream AtlasDotStream;
typedef struct {
    size_t visible_bytes;
    int64_t counted_tokens; // -1 until a valid report
    bool done;
    bool accepted;
} AtlasDotStreamProgress;

AtlasDotStream *atlas_dot_stream_new(void);
void atlas_dot_stream_free(AtlasDotStream *stream);
// 'line' is borrowed for this call only. Progress contains no response pointers.
AtlasDotStreamProgress atlas_dot_stream_accept(AtlasDotStream *stream, const uint8_t *line, size_t len);
// Borrow exactly visible_bytes until the next accept/free. No trailing NUL.
const uint8_t *atlas_dot_stream_text(const AtlasDotStream *stream);
// 0 complete, 1 incomplete, 2 model reply limit
uint8_t atlas_dot_stream_finish(const AtlasDotStream *stream);
