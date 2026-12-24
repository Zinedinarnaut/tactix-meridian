//! Encode the existing BrowserSession Codable schema. Preserve array order,
//! empty tabs, and duplicate IDs. Restoration owns duplicate-ID repair.
use serde::{Serialize, Serializer};
use std::{ptr, slice, str};

#[repr(C)]
pub struct SavedTab {
    id: [u8; 16],
    url_len: usize,
    title_len: usize,
    pinned: u8,
}

#[repr(C)]
pub struct SessionBytes {
    data: *const u8,
    len: usize,
}

struct Id([u8; 16]);

impl Serialize for Id {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        const HEX: &[u8] = b"0123456789ABCDEF";
        let mut id = [b'-'; 36];
        let mut i = 0;
        for (index, byte) in self.0.iter().enumerate() {
            if matches!(index, 4 | 6 | 8 | 10) {
                i += 1;
            }
            id[i] = HEX[usize::from(byte >> 4)];
            id[i + 1] = HEX[usize::from(byte & 15)];
            i += 2;
        }
        serializer.serialize_str(str::from_utf8(&id).map_err(serde::ser::Error::custom)?)
    }
}

#[derive(Serialize)]
struct Tab<'a> {
    id: Id,
    url: &'a str,
    title: &'a str,
    #[serde(rename = "isPinned")]
    pinned: bool,
}

#[derive(Serialize)]
struct Session<'a> {
    tabs: Vec<Tab<'a>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    selection: Option<Id>,
}

fn encode(rows: &[SavedTab], text: &[u8], selection: Option<[u8; 16]>) -> Option<Vec<u8>> {
    let mut remaining = text;
    let mut tabs = Vec::with_capacity(rows.len());
    for row in rows {
        let (url, rest) = remaining.split_at_checked(row.url_len)?;
        let (title, rest) = rest.split_at_checked(row.title_len)?;
        remaining = rest;
        tabs.push(Tab {
            id: Id(row.id),
            url: str::from_utf8(url).ok()?,
            title: str::from_utf8(title).ok()?,
            pinned: match row.pinned {
                0 => false,
                1 => true,
                _ => return None,
            },
        });
    }
    if !remaining.is_empty() {
        return None;
    }
    let mut out = Vec::with_capacity(text.len().checked_add(rows.len().checked_mul(96)?)?);
    serde_json::to_writer(
        &mut out,
        &Session {
            tabs,
            selection: selection.map(Id),
        },
    )
    .ok()?;
    Some(out)
}

/// # Safety
/// Borrowed nonempty arrays must remain readable, initialized and immutable
/// for this call. Selection must be null or point to 16 readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_session_encode(
    rows: *const SavedTab,
    count: usize,
    text: *const u8,
    len: usize,
    selection: *const [u8; 16],
) -> SessionBytes {
    const FAILURE: SessionBytes = SessionBytes {
        data: ptr::null(),
        len: 0,
    };
    // Fall back to the original encoder on exceptionally large inputs.
    if count > 100_000
        || len > 64 * 1024 * 1024
        || (count > 0 && rows.is_null())
        || (len > 0 && text.is_null())
    {
        return FAILURE;
    }
    let rows = if count == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(rows, count) }
    };
    let text = if len == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(text, len) }
    };
    let Some(bytes) = encode(rows, text, unsafe { selection.as_ref().copied() }) else {
        return FAILURE;
    };
    let len = bytes.len();
    SessionBytes {
        data: Box::into_raw(bytes.into_boxed_slice()).cast(),
        len,
    }
}

/// # Safety
/// Supply exactly the unchanged buffer returned by atlas_session_encode once.
/// Do not read any part of the buffer after releasing it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_session_release(bytes: SessionBytes) {
    if !bytes.data.is_null() {
        let raw = ptr::slice_from_raw_parts_mut(bytes.data.cast_mut(), bytes.len);
        drop(unsafe { Box::from_raw(raw) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_native_schema_and_checks_lengths() {
        let row = SavedTab {
            id: [0xab; 16],
            url_len: 1,
            title_len: 2,
            pinned: 1,
        };
        let rows = &[row];
        let bytes = encode(rows, "xé".as_bytes(), Some([0xab; 16])).unwrap();
        let id = "ABABABAB-ABAB-ABAB-ABAB-ABABABABABAB";
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&bytes).unwrap(),
            serde_json::json!({"tabs":[{"url":"x","title":"é","id":id,"isPinned":true}],"selection":id})
        );
        assert_eq!(encode(&[], &[], None).unwrap(), br#"{"tabs":[]}"#);
        for bad in [b"x".as_slice(), b"xabc", &[0xff; 3]] {
            assert!(encode(rows, bad, None).is_none());
        }
    }
}
