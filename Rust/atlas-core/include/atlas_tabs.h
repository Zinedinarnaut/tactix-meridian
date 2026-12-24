#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Both functions borrow count rows and write to a disjoint buffer of count
// positions owned by the browser. There are no addresses, titles or tab IDs.
// Stable partition. On success every input position appears exactly once.
bool atlas_tabs_pinned_first(const uint8_t *pinned, size_t count, size_t *order);

// Times are seconds from one reference date. +infinity marks sleeping tabs.
// Returns positions to inspect in strip order, or SIZE_MAX for invalid input.
// These positions are only hints, never authorization to release a renderer.
size_t atlas_tabs_inactive(const double *last_active, size_t count, double now,
                           double interval, size_t *positions);
