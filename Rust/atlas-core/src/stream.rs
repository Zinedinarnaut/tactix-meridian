//! One SSE response. Retain only visible text, terminal state and a token count.
//! Network access, request credentials and delivery to the UI belong to the host.
use serde::de::{MapAccess, Visitor, value::MapAccessDeserializer};
use serde::{Deserialize, Deserializer};
use serde_json::value::RawValue;

const LIMIT: usize = 65_536;
const MAX_TOKENS: i64 = 1_000_000;

// Serde also accepts positional arrays for structs. A delta must be a JSON
// object with a named content field, never an array of unrelated strings.
struct Object<T>(T);

impl<'de, T: Deserialize<'de>> Deserialize<'de> for Object<T> {
    fn deserialize<D: Deserializer<'de>>(decoder: D) -> Result<Self, D::Error> {
        struct OnlyMap<T>(std::marker::PhantomData<T>);
        impl<'de, T: Deserialize<'de>> Visitor<'de> for OnlyMap<T> {
            type Value = Object<T>;

            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("an object")
            }

            fn visit_map<M: MapAccess<'de>>(self, map: M) -> Result<Self::Value, M::Error> {
                T::deserialize(MapAccessDeserializer::new(map)).map(Object)
            }
        }
        decoder.deserialize_map(OnlyMap(std::marker::PhantomData))
    }
}

#[derive(Deserialize)]
struct Event<'a> {
    choices: Vec<Object<Choice>>,
    // Decode optional metering separately. Bad metadata must never eat a reply.
    #[serde(borrow)]
    usage: Option<&'a RawValue>,
    #[serde(borrow)]
    x_groq: Option<&'a RawValue>,
}

#[derive(Deserialize)]
struct Choice {
    delta: Object<Delta>,
    finish_reason: Option<String>,
}

#[derive(Deserialize)]
struct Delta {
    content: Option<String>,
}

#[derive(Deserialize)]
struct Extension {
    usage: Object<Usage>,
}

#[derive(Deserialize)]
struct Usage {
    total_tokens: Option<i64>,
    prompt_tokens: Option<i64>,
    completion_tokens: Option<i64>,
    prompt_tokens_details: Option<Object<Details>>,
}

#[derive(Deserialize)]
struct Details {
    cached_tokens: Option<i64>,
}

impl Usage {
    fn counted(self) -> Option<i64> {
        let valid = |n: &i64| (0..=MAX_TOKENS).contains(n);
        let total = match self.total_tokens {
            Some(n) if valid(&n) => n,
            Some(_) => return None,
            None => {
                let sum =
                    self.prompt_tokens.filter(valid)? + self.completion_tokens.filter(valid)?;
                if !valid(&sum) {
                    return None;
                }
                sum
            }
        };
        let cached = self
            .prompt_tokens_details
            .and_then(|Object(d)| d.cached_tokens)
            .unwrap_or(0);
        if !(0..=total).contains(&cached) || cached > self.prompt_tokens.unwrap_or(total) {
            return None;
        }
        Some(total - cached)
    }
}

impl Event<'_> {
    fn tokens(&self) -> Option<i64> {
        self.usage
            .and_then(|raw| serde_json::from_str::<Object<Usage>>(raw.get()).ok())
            .and_then(|Object(usage)| usage.counted())
            .or_else(|| {
                let Object(extension) =
                    serde_json::from_str::<Object<Extension>>(self.x_groq?.get()).ok()?;
                extension.usage.0.counted()
            })
    }
}

#[derive(Default)]
pub struct Stream {
    text: String,
    counted: Option<i64>,
    reason: Option<String>,
    done: bool,
}

impl Stream {
    fn accept(&mut self, line: &str) -> bool {
        if self.done {
            return true;
        }
        let Some(payload) = line.strip_prefix("data:") else {
            return true;
        };
        let data = payload.trim();
        if data == "[DONE]" {
            self.done = true;
            return true;
        }
        if data.len() > LIMIT || !data.starts_with('{') {
            return false;
        }
        let Ok(event) = serde_json::from_str::<Event>(data) else {
            return false;
        };
        self.counted = event.tokens().or(self.counted);
        if event.choices.is_empty() {
            return true;
        }
        let [Object(choice)] = event.choices.as_slice() else {
            return false;
        };
        if self.reason.is_some() {
            return false;
        }
        if let Some(delta) = &choice.delta.0.content {
            if delta.len() > LIMIT - self.text.len() {
                return false;
            }
            self.text.push_str(delta);
        }
        self.reason.clone_from(&choice.finish_reason);
        true
    }

    fn finish(&self) -> u8 {
        match self.reason.as_deref() {
            Some("stop") if self.done && !self.text.trim().is_empty() => 0,
            Some("length") => 2,
            _ => 1,
        }
    }
}

#[repr(C)]
pub struct Progress {
    visible_bytes: usize,
    counted_tokens: i64,
    done: bool,
    accepted: bool,
}

#[unsafe(no_mangle)]
pub extern "C" fn atlas_dot_stream_new() -> *mut Stream {
    Box::into_raw(Box::default())
}

/// # Safety
/// A non-null pointer must be an exclusive, live handle from atlas_dot_stream_new.
/// This consumes the handle and invalidates any borrowed text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_stream_free(stream: *mut Stream) {
    if !stream.is_null() {
        drop(unsafe { Box::from_raw(stream) });
    }
}

/// # Safety
/// The stream must be exclusively owned. For a nonzero length the caller
/// supplies a readable buffer of that size, disjoint from the stream.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_stream_accept(
    stream: *mut Stream,
    line: *const u8,
    len: usize,
) -> Progress {
    let Some(stream) = (unsafe { stream.as_mut() }) else {
        return Progress {
            visible_bytes: 0,
            counted_tokens: -1,
            done: false,
            accepted: false,
        };
    };
    let accepted = if stream.done || len == 0 {
        true
    } else if line.is_null() || len > isize::MAX as usize {
        false
    } else {
        let bytes = unsafe { std::slice::from_raw_parts(line, len) };
        std::str::from_utf8(bytes).is_ok_and(|line| stream.accept(line))
    };
    Progress {
        visible_bytes: stream.text.len(),
        counted_tokens: stream.counted.unwrap_or(-1),
        done: stream.done,
        accepted,
    }
}

/// # Safety
/// Supply a live handle. Read only the last reported byte count and finish
/// copying the text before mutating or freeing the handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_stream_text(stream: *const Stream) -> *const u8 {
    unsafe { stream.as_ref() }.map_or(std::ptr::null(), |s| s.text.as_ptr())
}

/// # Safety
/// Supply a live handle with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_stream_finish(stream: *const Stream) -> u8 {
    unsafe { stream.as_ref() }.map_or(1, Stream::finish)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requires_visible_text_and_both_end_signals() {
        let mut stream = Stream::default();
        assert!(stream.accept(": keepalive"));
        assert!(stream.accept(r#"data: {"choices":[{"delta":{"reasoning":"hidden"}}]}"#));
        assert!(stream.text.is_empty());
        assert!(stream.accept(
            r#"data: {"choices":[{"delta":{"content":"Hello 🌏"},"finish_reason":"stop"}]}"#
        ));
        assert_eq!(stream.finish(), 1);
        assert!(!stream.accept(r#"data: {"choices":[{"delta":{"content":"late"}}]}"#));
        assert!(stream.accept("data: [DONE]"));
        assert_eq!(stream.finish(), 0);
        assert_eq!(stream.text, "Hello 🌏");
        let mut truncated = Stream::default();
        assert!(truncated.accept(
            r#"data: {"choices":[{"delta":{"content":"Part"},"finish_reason":"length"}]}"#
        ));
        assert_eq!(truncated.finish(), 2);
    }

    #[test]
    fn malformed_events_cannot_append_bytes() {
        for input in [
            r#"data: {"choices":[{"delta":["private"]}]}"#,
            r#"data: {"choices":[[{"content":"private"}]]}"#,
            r#"data: {"choices":[{"delta":{}},{"delta":{}}]}"#,
            r#"data: {"choices":[{"delta":{"content":12}}]}"#,
            r#"data: {"choices":[{"delta":{"content":"unfinished}"#,
            r#"data: {"error":{"message":"private"}}"#,
        ] {
            let mut stream = Stream::default();
            assert!(!stream.accept(input));
            assert!(stream.text.is_empty());
        }
    }

    #[test]
    fn usage_is_bounded_and_never_added_twice() {
        let mut stream = Stream::default();
        for _ in 0..2 {
            assert!(stream.accept(r#"data: {"choices":[],"usage":{"total_tokens":"bad"},"x_groq":{"usage":{"prompt_tokens":90,"completion_tokens":10,"prompt_tokens_details":{"cached_tokens":44}}}}"#));
        }
        for invalid in [
            r#"{"total_tokens":9223372036854775807}"#,
            r#"{"prompt_tokens":999999,"completion_tokens":2}"#,
            r#"{"total_tokens":10,"prompt_tokens_details":{"cached_tokens":-1}}"#,
            r#"{"total_tokens":10,"prompt_tokens":1,"prompt_tokens_details":{"cached_tokens":2}}"#,
            "[1,1,0,null]",
        ] {
            assert!(stream.accept(&format!(r#"data: {{"choices":[],"usage":{invalid}}}"#)));
            assert_eq!(stream.counted, Some(56));
        }
    }

    #[test]
    fn response_limit_counts_bytes_and_rejects_whole_events() {
        let mut stream = Stream::default();
        let event =
            |text: &str| format!(r#"data: {{"choices":[{{"delta":{{"content":"{text}"}}}}]}}"#);
        let half = "🌏".repeat(LIMIT / 8);
        assert!(stream.accept(&event(&half)));
        assert!(stream.accept(&event(&half)));
        assert!(!stream.accept(&event("x")));
        assert_eq!(stream.text.len(), LIMIT);
        assert!(!Stream::default().accept(&event(&half.repeat(2))));
    }

    #[test]
    fn ffi_borrows_exact_byte_ranges() {
        let stream = atlas_dot_stream_new();
        let event =
            br#"data: {"choices":[{"delta":{"content":"a\u0000b"},"finish_reason":"stop"}]}"#;
        unsafe {
            assert!(!atlas_dot_stream_accept(stream, std::ptr::null(), 2).accepted);
            assert!(!atlas_dot_stream_accept(stream, [255].as_ptr(), 1).accepted);
            let state = atlas_dot_stream_accept(stream, event.as_ptr(), event.len());
            assert!(state.accepted && !state.done);
            assert_eq!(state.counted_tokens, -1);
            assert_eq!(state.visible_bytes, 3);
            assert_eq!(
                std::slice::from_raw_parts(atlas_dot_stream_text(stream), 3),
                b"a\0b"
            );
            assert_eq!(atlas_dot_stream_finish(stream), 1);
            atlas_dot_stream_free(stream);
        }
    }
}
