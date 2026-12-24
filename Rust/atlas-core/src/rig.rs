//! Build bounded, credential-free streaming completions in Rig. Only the
//! resulting body may leave this function. URLSession owns the route, headers,
//! cancellation, retries and usage metering, including when MEN is active.
use rig_core::{
    completion::{CompletionRequest, Effort, Reasoning},
    message::Message,
    providers::{
        groq::{GPT_OSS_120B, QWEN3_8_27B, extension::GroqOptions},
        openai::{
            OpenAIConfig,
            wire::{Auth, GROQ},
        },
    },
    wire::{Body, Mode, Wire},
};
use serde_json::Value;
use std::{ptr, slice, str};

const SYSTEM_LIMIT: usize = 2_048;
const INPUT_LIMIT: usize = 5_000;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Text {
    data: *const u8,
    len: usize,
}

impl Text {
    // SAFETY: The caller guarantees a readable, immutable input for this call.
    unsafe fn read(&self, limit: usize) -> Option<&str> {
        if self.len == 0 {
            return Some("");
        }
        if self.len > limit || self.data.is_null() {
            return None;
        }
        str::from_utf8(unsafe { slice::from_raw_parts(self.data, self.len) }).ok()
    }
}

fn completion(
    system: &str,
    prompt: &str,
    user: &str,
    answer: &str,
    effort: u8,
    tokens: usize,
) -> Option<Vec<u8>> {
    // Each route has a narrower allowance in Swift. Research can reserve
    // more room for citations and fewer output tokens than ordinary chat.
    let used = prompt.len() + user.len() + answer.len();
    if system.is_empty()
        || system.len() > SYSTEM_LIMIT
        || prompt.is_empty()
        || used > INPUT_LIMIT
        || !(1..=3_072).contains(&tokens)
        || used + tokens > 7_350
        || user.is_empty() != answer.is_empty()
    {
        return None;
    }

    let (model, reasoning) = match effort {
        0 => (QWEN3_8_27B, Reasoning::Off),
        1 => (GPT_OSS_120B, Effort::Low.into()),
        2 => (GPT_OSS_120B, Effort::Medium.into()),
        3 => (GPT_OSS_120B, Effort::High.into()),
        _ => return None,
    };
    let mut request = CompletionRequest::new(Message::user(prompt))
        .preamble(system)
        .max_tokens(tokens as u64)
        .reasoning(reasoning)
        .provider_option(GroqOptions::new().include_reasoning(false));
    if !user.is_empty() {
        request = request
            .message(Message::user(user))
            .message(Message::assistant(answer));
    }
    request.validate_message_content().ok()?;

    // The host handles usage from the terminal chunk. Rig's optional HTTP
    // transports are disabled and there is no environment credential lookup.
    let mut dialect = GROQ;
    dialect.quirks.stream_include_usage = false;
    let wire = OpenAIConfig::with_key(&dialect, "")
        .with_auth(Auth::OptionalBearer)
        .chat(model);
    let encoded = wire.encode(request, Mode::Streaming).ok()?;
    let Body::Bytes(bytes) = encoded.request.into_body() else {
        return None;
    };

    // Preserve the existing endpoint contract. Rig uses legacy max_tokens
    // and encodes the one system string as a list of typed content parts.
    let mut body: Value = serde_json::from_slice(&bytes).ok()?;
    let cap = body.as_object_mut()?.remove("max_tokens")?;
    body["max_completion_tokens"] = cap;
    let content = body.pointer_mut("/messages/0/content")?;
    let text = content.pointer_mut("/0/text")?.take();
    *content = text;
    serde_json::to_vec(&body).ok()
}

/// # Safety
/// Every nonempty span must be readable and immutable through return. The
/// output must be writable for capacity bytes and separate from the inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_rig_encode(
    system: Text,
    prompt: Text,
    previous_user: Text,
    previous_assistant: Text,
    effort: u8,
    tokens: usize,
    out: *mut u8,
    capacity: usize,
) -> usize {
    if out.is_null() || capacity == 0 {
        return 0;
    }
    let encode = || unsafe {
        completion(
            system.read(SYSTEM_LIMIT)?,
            prompt.read(INPUT_LIMIT)?,
            previous_user.read(INPUT_LIMIT)?,
            previous_assistant.read(INPUT_LIMIT)?,
            effort,
            tokens,
        )
    };
    let Some(body) = encode() else { return 0 };
    if body.len() > capacity {
        return 0;
    }
    unsafe { ptr::copy_nonoverlapping(body.as_ptr(), out, body.len()) };
    body.len()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_an_intact_pair_and_bounded_turn_can_enter_the_model() {
        for (user, answer) in [("question", ""), ("", "answer")] {
            assert!(completion("system", "prompt", user, answer, 1, 512).is_none());
        }
        let encode =
            |prompt: &str, effort, tokens| completion("system", prompt, "", "", effort, tokens);
        assert!(encode("prompt", 4, 512).is_none());
        assert!(encode("prompt", 1, 0).is_none());
        assert!(encode("prompt", 1, 3_073).is_none());
        assert!(encode("", 1, 512).is_none());
        assert!(encode(&"🦀".repeat(1_251), 1, 512).is_none());
        assert!(encode(&"x".repeat(5_000), 3, 3_072).is_none());
        let encoded = encode(&"\0".repeat(5_000), 1, 1_536).unwrap();
        assert!(encoded.len() <= 48 * 1024);
        let body: Value = serde_json::from_slice(&encoded).unwrap();
        assert_eq!(body["messages"].as_array().unwrap().len(), 2);
        assert!(!body.as_object().unwrap().contains_key("tools"));
    }

    #[test]
    fn ffi_rejects_invalid_spans_without_partial_writes() {
        fn text(s: &'static [u8]) -> Text {
            Text {
                data: s.as_ptr(),
                len: s.len(),
            }
        }
        let empty = Text {
            data: ptr::null(),
            len: 0,
        };
        let mut output = [0x7fu8; 512];
        let mut encode = |prompt, cap| unsafe {
            atlas_dot_rig_encode(
                text(b"system"),
                prompt,
                empty,
                empty,
                1,
                512,
                output.as_mut_ptr(),
                cap,
            )
        };
        for bad in [
            Text {
                data: ptr::null(),
                len: 1,
            },
            text(&[0xff]),
            empty,
        ] {
            assert_eq!(encode(bad, 512), 0);
        }
        assert_eq!(encode(text(b"question"), 20), 0);
        assert_eq!(output, [0x7fu8; 512]);
    }

    #[test]
    fn typed_completions_keep_the_exact_stream_contract() {
        for (effort, expected, model) in [
            (0, "none", QWEN3_8_27B),
            (1, "low", GPT_OSS_120B),
            (2, "medium", GPT_OSS_120B),
            (3, "high", GPT_OSS_120B),
        ] {
            let prompt = "🦀\n[1] literal \"tools\": [\"anything\"]";
            let encoded =
                completion("untrusted excerpts", prompt, "Hi", "Hello", effort, 512).unwrap();
            let actual: Value = serde_json::from_slice(&encoded).unwrap();
            assert_eq!(
                actual,
                json!({
                    "model":model, "stream": true, "max_completion_tokens": 512,
                    "reasoning_effort": expected, "include_reasoning": false,
                    "messages":[
                        {"role":"system","content":"untrusted excerpts"},
                        {"role":"user","content":"Hi"},
                        {"role":"assistant","content":"Hello"},
                        {"role":"user","content":prompt}
                    ]
                })
            );
        }
    }
}
