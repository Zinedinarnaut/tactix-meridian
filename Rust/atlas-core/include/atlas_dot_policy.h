#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Dates use seconds from one reference date. Paused jobs use infinity.
// SIZE_MAX means no eligible job. Input order breaks ties.
size_t atlas_dot_next_job(const double *times, size_t count);

enum {
    ATLAS_DOT_DENY = 0,
    ATLAS_DOT_PAUSE = 1,
    ATLAS_DOT_ADVANCE = 2,
    ATLAS_DOT_KEEP = 3
};
uint8_t atlas_dot_claim(double now, double due, bool once, bool local,
                        bool same_provider, bool cloud, bool same_key);

// UTF-8 rows separated by LF: question, then up to 50 notes oldest first.
// Each row contains only normalized, space-separated words. Output holds
// three note indices. Return the number written, or zero on invalid input.
size_t atlas_dot_rank_notes(const uint8_t *text, size_t length, size_t output[3]);
