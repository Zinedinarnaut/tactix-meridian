#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Route: 0 invalid, 1 chat, 2 voice, 3 research, 4 page, 5 skill,
// 6 standalone schedule, 7 local calculator. Scheduled research keeps route 3.
uint8_t atlas_dot_route(bool search, bool calculator, bool swarm, bool scheduled,
                        bool attached, bool skill, bool voice);
bool atlas_dot_allows_context(uint8_t route);

typedef struct {
    uint8_t effort;
    bool fast_conversation;
} AtlasDotReplyPlan;

// Mode: 0 adaptive, 1 fast, 2 deep. Setting and effort: 0 low, 1 medium, 2 high.
AtlasDotReplyPlan atlas_dot_reply_plan(uint8_t route, bool scheduled, bool cloud,
                                       uint8_t mode, uint8_t setting,
                                       size_t prompt_bytes, bool complex_prompt);
size_t atlas_dot_prompt_limit(bool cloud, bool extended_local,
                             size_t completion_tokens, size_t max_prompt_bytes);
