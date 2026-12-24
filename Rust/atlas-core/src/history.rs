//! A bounded inverted index for Smart History. Each hashed byte pair or
//! triple maps to a bitmap of visits. Always verify surviving bits against
//! the full text. Hash collisions can only cost extra comparisons.
use std::slice;

const BUCKETS: usize = 4096;
const MAX_ROWS: usize = 8192;
const MAX_TEXT: usize = 8 * 1024 * 1024;

pub struct Index {
    capacity: usize,
    rows: Vec<Option<String>>,
    postings: Vec<u64>,
    unchecked: Vec<u64>,
    bytes: usize,
}

#[derive(Clone, Copy, Debug, PartialEq)]
#[repr(C)]
pub struct Hit {
    offset: usize,
    verify_text: bool,
}

fn printable(text: &[u8]) -> bool {
    text.iter().all(|b| (b' '..=b'~').contains(b))
}

// Both lengths share the table. Only printable ASCII is indexed.
fn bucket(bytes: &[u8]) -> usize {
    let key = bytes.iter().fold(0u32, |k, b| (k << 8) | u32::from(*b));
    (key.wrapping_mul(0x9e37_79b1) >> (32 - BUCKETS.trailing_zeros())) as usize
}

fn near(a: &[u8], b: &[u8]) -> bool {
    if a.len().abs_diff(b.len()) > 1 {
        return false;
    }
    let i = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    if a.len() > b.len() {
        return a[i + 1..] == b[i..];
    }
    if b.len() > a.len() {
        return b[i + 1..] == a[i..];
    }
    i == a.len()
        || a[i + 1..] == b[i + 1..]
        || (i + 1 < a.len() && a[i] == b[i + 1] && a[i + 1] == b[i] && a[i + 2..] == b[i + 2..])
}

impl Index {
    fn new(count: usize) -> Self {
        let blocks = count.div_ceil(64);
        Self {
            capacity: count,
            rows: Vec::with_capacity(count),
            postings: vec![0; BUCKETS * blocks],
            unchecked: vec![0; blocks],
            bytes: 0,
        }
    }

    fn push(&mut self, value: &[u8]) -> bool {
        let row = self.rows.len();
        if row >= self.capacity {
            return false;
        }
        let block = row / 64;
        let bit = 1u64 << (row % 64);
        if value.is_empty() || value.len() > MAX_TEXT - self.bytes || !printable(value) {
            self.unchecked[block] |= bit;
            self.rows.push(None);
            return true;
        }
        let Ok(text) = std::str::from_utf8(value) else {
            return false;
        };
        let text = text.to_ascii_lowercase();
        self.bytes += text.len();
        for width in [2, 3] {
            for gram in text.as_bytes().windows(width) {
                self.postings[bucket(gram) * self.unchecked.len() + block] |= bit;
            }
        }
        self.rows.push(Some(text));
        true
    }

    fn search(&self, query: &str, phrases: usize, out: &mut [Hit]) -> Option<usize> {
        if self.rows.len() != self.capacity || out.len() != self.capacity {
            return None;
        }
        let terms: Vec<_> = query.split('\0').collect();
        if phrases > terms.len()
            || terms
                .iter()
                .any(|s| s.is_empty() || !printable(s.as_bytes()))
        {
            return None;
        }
        let blocks = self.unchecked.len();
        let mut possible = vec![u64::MAX; blocks];
        for (i, term) in terms.iter().enumerate() {
            let bytes = term.as_bytes();
            let fuzzy = i >= phrases && (5..=32).contains(&bytes.len());
            // Leave a gap between the two anchors. One edit, even a swap of
            // adjacent letters, cannot damage both of them.
            let width = if fuzzy {
                ((bytes.len() - 1) / 2).min(3)
            } else {
                bytes.len().min(3)
            };
            if width < 2 {
                continue;
            }
            let first = bucket(&bytes[..width]) * blocks;
            let last = bucket(&bytes[bytes.len() - width..]) * blocks;
            for (block, mask) in possible.iter_mut().enumerate() {
                let a = self.postings[first + block];
                let b = self.postings[last + block];
                *mask &= if fuzzy { a | b } else { a & b };
            }
        }
        let mut written = 0;
        for (block, mask) in possible.into_iter().enumerate() {
            let mut hits = mask | self.unchecked[block];
            while hits != 0 {
                let offset = block * 64 + hits.trailing_zeros() as usize;
                hits &= hits - 1;
                let Some(row) = self.rows.get(offset) else {
                    break;
                };
                if let Some(text) = row
                    && !terms.iter().enumerate().all(|(i, term)| {
                        text.contains(*term)
                            || (i >= phrases
                                && (5..=32).contains(&term.len())
                                && text
                                    .as_bytes()
                                    .split(|b| !b.is_ascii_alphanumeric())
                                    .any(|part| near(term.as_bytes(), part)))
                    })
                {
                    continue;
                }
                out[written] = Hit {
                    offset,
                    verify_text: row.is_none(),
                };
                written += 1;
            }
        }
        Some(written)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn atlas_history_new(count: usize) -> *mut Index {
    if count == 0 || count > MAX_ROWS {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Index::new(count)))
}

/// # Safety
/// Free a live, exclusively owned handle once. Null is allowed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_history_free(index: *mut Index) {
    if !index.is_null() {
        drop(unsafe { Box::from_raw(index) });
    }
}

/// # Safety
/// Supply an exclusive live handle and a separate readable UTF-8 buffer for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_history_append(
    index: *mut Index,
    text: *const u8,
    length: usize,
) -> bool {
    let Some(index) = (unsafe { index.as_mut() }) else {
        return false;
    };
    if length == 0 || length > MAX_TEXT {
        return index.push(&[]);
    }
    if text.is_null() {
        return false;
    }
    index.push(unsafe { slice::from_raw_parts(text, length) })
}

/// # Safety
/// Provide a live, immutable index, a readable query buffer, and a separate
/// aligned, initialized, writable buffer of capacity Hit records.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_history_query(
    index: *const Index,
    query: *const u8,
    length: usize,
    phrases: usize,
    output: *mut Hit,
    capacity: usize,
) -> usize {
    let Some(index) = (unsafe { index.as_ref() }) else {
        return usize::MAX;
    };
    if output.is_null() || capacity != index.capacity || query.is_null() || length > 16384 {
        return usize::MAX;
    }
    let Ok(input) = std::str::from_utf8(unsafe { slice::from_raw_parts(query, length) }) else {
        return usize::MAX;
    };
    let result = unsafe { slice::from_raw_parts_mut(output, capacity) };
    index.search(input, phrases, result).unwrap_or(usize::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;

    const BLANK: Hit = Hit {
        offset: 0,
        verify_text: false,
    };

    #[test]
    fn preserves_all_single_edits_across_anchor_boundaries() {
        let alphabet = b"abcdefghijklmnopqrstuvwxyzaabbcc";
        for len in 5..=32 {
            let word = &alphabet[..len];
            let mut variants = vec![word.to_vec()];
            for i in 0..len {
                let mut v = word.to_vec();
                v.remove(i);
                variants.push(v);
                let mut v = word.to_vec();
                v[i] = b'z';
                variants.push(v);
                let mut v = word.to_vec();
                v.insert(i, b'z');
                variants.push(v);
                if i > 0 {
                    let mut v = word.to_vec();
                    v.swap(i - 1, i);
                    variants.push(v);
                }
            }
            let mut index = Index::new(variants.len());
            for variant in &variants {
                assert!(index.push(variant));
            }
            let mut hits = vec![BLANK; variants.len()];
            assert_eq!(
                index.search(std::str::from_utf8(word).unwrap(), 0, &mut hits),
                Some(variants.len())
            );
            assert!(
                hits.iter()
                    .enumerate()
                    .all(|(i, h)| h.offset == i && !h.verify_text)
            );
        }
    }

    #[test]
    fn exact_phrases_typo_tolerance_and_platform_rows() {
        let mut index = Index::new(4);
        for row in ["One Repository", "One Repositroy", "One Website", "東京"] {
            assert!(index.push(row.as_bytes()));
        }
        assert!(!index.push(b"overflow"));
        let mut hits = [BLANK; 4];
        assert_eq!(index.search("one\0repository", 1, &mut hits), Some(3));
        assert_eq!(
            hits[..3].iter().map(|x| x.offset).collect::<Vec<_>>(),
            [0, 1, 3]
        );
        assert!(hits[2].verify_text);
        assert_eq!(index.search("one repository", 1, &mut hits), Some(2));
        assert_eq!(hits[0], BLANK);
        assert!(hits[1].verify_text);
        assert_eq!(index.search("xyz", 0, &mut hits), Some(1));
        assert_eq!(index.search("東京", 0, &mut hits), None);
        assert_eq!(index.search("one", 2, &mut hits), None);
        assert_eq!(index.search("one\0", 1, &mut hits), None);
    }

    #[test]
    fn ffi_fails_closed_on_incomplete_or_mismatched_snapshot() {
        let ptr = atlas_history_new(2);
        assert!(!ptr.is_null());
        assert!(atlas_history_new(usize::MAX).is_null());
        let mut hits = [BLANK; 2];
        unsafe {
            assert!(atlas_history_append(ptr, b"foo".as_ptr(), 3));
            assert_eq!(
                atlas_history_query(ptr, b"foo".as_ptr(), 3, 0, hits.as_mut_ptr(), 2),
                usize::MAX
            );
            assert!(atlas_history_append(ptr, b"bar".as_ptr(), 3));
            assert_eq!(
                atlas_history_query(ptr, b"foo".as_ptr(), 3, 0, hits.as_mut_ptr(), 1),
                usize::MAX
            );
            assert_eq!(
                atlas_history_query(ptr, b"bar".as_ptr(), 3, 0, hits.as_mut_ptr(), 2),
                1
            );
            assert_eq!(hits[0].offset, 1);
            atlas_history_free(ptr);
        }
    }
}
