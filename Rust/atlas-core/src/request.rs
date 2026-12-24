//! Dot request policy. Only classification flags and counts cross this ABI.
//! Text, permissions, credentials and the actual model calls stay with Atlas.

const INVALID: u8 = 0;
const CHAT: u8 = 1;
const VOICE: u8 = 2;
const RESEARCH: u8 = 3;
const PAGE: u8 = 4;
const SKILL: u8 = 5;
const SCHEDULED: u8 = 6;
const CALCULATOR: u8 = 7;

#[unsafe(no_mangle)]
pub extern "C" fn atlas_dot_route(
    search: bool,
    calculator: bool,
    swarm: bool,
    scheduled: bool,
    attached: bool,
    skill: bool,
    voice: bool,
) -> u8 {
    let research = search || swarm;
    let tool = research || calculator;
    if (calculator && research)
        || (attached && (tool || scheduled))
        || (skill && (tool || attached || scheduled))
    {
        INVALID
    } else if calculator {
        CALCULATOR
    } else if research {
        RESEARCH
    } else if scheduled {
        SCHEDULED
    } else if attached {
        PAGE
    } else if skill {
        SKILL
    } else if voice {
        VOICE
    } else {
        CHAT
    }
}

/// The host must still check ownership, sensitivity and completion of a pair.
#[unsafe(no_mangle)]
pub extern "C" fn atlas_dot_allows_context(route: u8) -> bool {
    matches!(route, CHAT | VOICE)
}

const ADAPTIVE: u8 = 0;
const FAST: u8 = 1;
const DEEP: u8 = 2;
const LOW: u8 = 0;
const MEDIUM: u8 = 1;
const HIGH: u8 = 2;

#[repr(C)]
pub struct ReplyPlan {
    pub effort: u8,
    pub fast_conversation: bool,
}

#[unsafe(no_mangle)]
pub extern "C" fn atlas_dot_reply_plan(
    route: u8,
    scheduled: bool,
    cloud: bool,
    mode: u8,
    setting: u8,
    prompt_bytes: usize,
    complex: bool,
) -> ReplyPlan {
    // A scheduled search still uses the research coordinator, at low effort.
    let (effort, fast_conversation) = match route {
        _ if scheduled => (LOW, false),
        RESEARCH | PAGE | SKILL => (setting.min(HIGH), false),
        VOICE => (LOW, cloud),
        CHAT => match mode {
            FAST => (LOW, cloud),
            DEEP => (HIGH, false),
            ADAPTIVE if setting == HIGH || prompt_bytes > 800 || complex => (HIGH, false),
            _ => (MEDIUM, false),
        },
        _ => (LOW, false),
    };
    ReplyPlan {
        effort,
        fast_conversation,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn atlas_dot_prompt_limit(
    cloud: bool,
    extended_local: bool,
    completion_tokens: usize,
    max_prompt_bytes: usize,
) -> usize {
    if cloud {
        6_950usize
            .saturating_sub(completion_tokens)
            .min(max_prompt_bytes)
    } else if extended_local {
        6_000
    } else {
        1_700
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_direct_conversations_can_get_private_context() {
        for mask in 0..128 {
            let bit = |n: i32| mask & (1 << n) != 0;
            let route = atlas_dot_route(bit(0), bit(1), bit(2), bit(3), bit(4), bit(5), bit(6));
            assert_eq!(atlas_dot_allows_context(route), mask & 63 == 0);
            if route != INVALID {
                assert_eq!(route == RESEARCH, bit(0) || bit(2));
                assert_eq!(route == CALCULATOR, bit(1));
                assert_eq!(route == SKILL, bit(5));
                assert_eq!(route == PAGE, bit(4));
            }
        }
    }

    #[test]
    fn standalone_routes_ignore_chat_preferences() {
        for route in [PAGE, SKILL, RESEARCH] {
            let plan = atlas_dot_reply_plan(route, false, true, FAST, HIGH, 12, false);
            assert_eq!(plan.effort, HIGH);
            assert!(!plan.fast_conversation);
        }
        for route in [RESEARCH, SCHEDULED] {
            let plan = atlas_dot_reply_plan(route, true, true, DEEP, HIGH, 801, true);
            assert_eq!(plan.effort, LOW);
            assert!(!plan.fast_conversation);
        }
    }

    #[test]
    fn adaptive_boundaries_and_voice_priority() {
        for (bytes, complex, expected) in
            [(800, false, MEDIUM), (801, false, HIGH), (1, true, HIGH)]
        {
            assert_eq!(
                atlas_dot_reply_plan(CHAT, false, true, ADAPTIVE, LOW, bytes, complex).effort,
                expected
            );
        }
        for cloud in [false, true] {
            for (route, mode) in [(VOICE, DEEP), (CHAT, FAST)] {
                let plan = atlas_dot_reply_plan(route, false, cloud, mode, HIGH, 801, true);
                assert_eq!(plan.effort, LOW);
                assert_eq!(plan.fast_conversation, cloud);
            }
        }
    }

    #[test]
    fn budgets_are_bounded() {
        assert_eq!(atlas_dot_prompt_limit(true, false, 1536, 5000), 5000);
        assert_eq!(atlas_dot_prompt_limit(true, false, 3072, 5000), 3878);
        assert_eq!(atlas_dot_prompt_limit(true, true, usize::MAX, 5000), 0);
        assert_eq!(atlas_dot_prompt_limit(false, true, 3072, 5000), 6000);
        assert_eq!(atlas_dot_prompt_limit(false, false, 3072, 5000), 1700);
    }
}
