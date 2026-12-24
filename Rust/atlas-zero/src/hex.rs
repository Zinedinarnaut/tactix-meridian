// SPDX-License-Identifier: Apache-2.0
// Rust port of Vercel Labs zerolang 02fe899, src/verify/{parse-hex,bytes}.ts.
// Changes: the parser enforces explicit byte limits on leaves, programs and test inputs.
// Rulers and assembly comments are display aids. Neither sets instruction bytes.
use super::SIZE;
use std::fmt::Write;

pub(crate) fn parse(text: &str) -> Result<[u8; SIZE], String> {
    if text.len() > 4096 {
        return Err("view-too-large".into());
    }
    let bytes = parse_hex(text, SIZE)?;
    if bytes.is_empty() {
        return Err("empty-input".into());
    }
    bytes.try_into().map_err(|_| "bad-length".into())
}

/// Read a bounded hex view. Empty byte sequences are legal for program inputs.
pub fn parse_hex(text: &str, capacity: usize) -> Result<Vec<u8>, String> {
    if text.len() > 65536 || capacity > 4096 {
        return Err("view-too-large".into());
    }
    let mut bytes = Vec::with_capacity(capacity.min(text.len() / 2));
    for (index, line) in text.lines().enumerate() {
        let error = |kind| format!("{kind} on line {}", index + 1);
        let mut body = line.split(';').next().unwrap_or_default().trim();
        if let Some((head, tail)) = body.split_once(':')
            && head.len() <= 8
        {
            let head = head.trim();
            let digits = head.strip_prefix("0x").unwrap_or(head);
            if digits.is_empty() || !digits.bytes().all(|c| c.is_ascii_hexdigit()) {
                return Err(error("bad-offset"));
            }
            body = tail;
        }
        for token in body.split_whitespace() {
            if !token.bytes().all(|c| c.is_ascii_hexdigit()) {
                return Err(error("bad-hex"));
            }
            if !token.len().is_multiple_of(2) {
                return Err(error("odd-digit"));
            }
            for i in (0..token.len()).step_by(2) {
                if bytes.len() == capacity {
                    return Err(error("capacity-overflow"));
                }
                bytes.push(u8::from_str_radix(&token[i..i + 2], 16).map_err(|_| error("bad-hex"))?);
            }
        }
    }
    Ok(bytes)
}

pub(crate) fn render(bytes: &[u8; SIZE]) -> String {
    let mut out = String::with_capacity(4 * 18);
    for (index, word) in bytes.as_chunks::<4>().0.iter().enumerate() {
        write!(&mut out, "{:04x}:", index * 4).unwrap();
        for b in word {
            write!(&mut out, " {b:02x}").unwrap();
        }
        out.push('\n');
    }
    out
}
