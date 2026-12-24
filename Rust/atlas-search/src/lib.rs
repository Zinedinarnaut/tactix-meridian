//! A conservative substring filter. Every true match must contain all of
//! the query's one-, two- and three-byte sequences. Collisions only admit
//! extra candidates. Foundation checks those and handles localized matching.
use std::slice;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct AtlasSearchKey {
    bits: [u64; 4],
}

const ALL: AtlasSearchKey = AtlasSearchKey {
    bits: [u64::MAX; 4],
};

fn fingerprint(text: &[u8]) -> AtlasSearchKey {
    let mut bits = [0u64; 4];
    let mut window = 0u32;
    for (index, &byte) in text.iter().enumerate() {
        // Unicode and control characters need the platform's collation.
        if !(b' '..=b'~').contains(&byte) {
            return ALL;
        }
        let ch = byte.to_ascii_lowercase();
        bits[0] |= 1 << (ch & 63);
        window = (window << 8) | u32::from(ch);
        if index > 0 {
            let pair = (window & 0xffff).wrapping_mul(0x9e37_79b1);
            bits[1] |= 1 << (pair >> 26);
        }
        if index > 1 {
            let triple = (window & 0xff_ffff).wrapping_mul(0x9e37_79b1);
            bits[2 + (triple >> 31) as usize] |= 1 << ((triple >> 25) & 63);
        }
    }
    AtlasSearchKey { bits }
}

impl AtlasSearchKey {
    fn permits(&self, term: &Self) -> bool {
        self.bits
            .iter()
            .zip(&term.bits)
            .all(|(set, wanted)| set & wanted == *wanted)
    }
}

/// # Safety
/// The caller lends a readable byte buffer of `length` bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_search_key(text: *const u8, length: usize) -> AtlasSearchKey {
    if text.is_null() || length > isize::MAX as usize {
        return ALL;
    }
    // SAFETY: Swift passes its contiguous UTF-8 buffer for this call only.
    fingerprint(unsafe { slice::from_raw_parts(text, length) })
}

/// # Safety
/// Rows and output must be separate aligned buffers of `count` keys and
/// writable indices respectively. Term has `length` readable bytes and
/// must not alias the output. No allocation crosses the ABI.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_search_candidates(
    rows: *const AtlasSearchKey,
    count: usize,
    term: *const u8,
    length: usize,
    output: *mut usize,
) -> usize {
    if count == 0 {
        return 0;
    }
    if rows.is_null()
        || output.is_null()
        || count > isize::MAX as usize / size_of::<AtlasSearchKey>()
    {
        return usize::MAX;
    }
    // SAFETY: the caller lends the same buffer as atlas_search_key.
    let query = unsafe { atlas_search_key(term, length) };
    if query == ALL || length == 0 {
        return usize::MAX;
    }
    // SAFETY: checked lengths above, storage owned by the Swift caller.
    let keys = unsafe { slice::from_raw_parts(rows, count) };
    let mut matched = 0;
    for (index, row) in keys.iter().enumerate() {
        if row.permits(&query) {
            // SAFETY: at most one write per input and matched <= index < count.
            unsafe { output.add(matched).write(index) };
            matched += 1;
        }
    }
    matched
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn never_drops_a_printable_substring() {
        let text: Vec<u8> = (32..=126).chain((32..=126).rev()).collect();
        let row = fingerprint(&text);
        for start in 0..text.len() {
            for end in start + 1..=text.len() {
                assert!(row.permits(&fingerprint(&text[start..end].to_ascii_uppercase())));
            }
        }
        assert!(
            fingerprint(b"Title https://docs.example.org/article")
                .permits(&fingerprint(b"DOCS.EX"))
        );
    }

    #[test]
    fn ordered_candidates_keep_ambiguous_rows_and_respect_bounds() {
        let keys = [
            fingerprint(b"x"),
            fingerprint(b"Atlas"),
            fingerprint("café".as_bytes()),
            fingerprint(b"hidden\0title"),
            fingerprint(b"y"),
            fingerprint(b"ATLAS"),
        ];
        let mut indices = [99; 7];
        let run = |query: &[u8], out: &mut [usize; 7]| unsafe {
            atlas_search_candidates(
                keys.as_ptr(),
                keys.len(),
                query.as_ptr(),
                query.len(),
                out.as_mut_ptr(),
            )
        };
        assert_eq!(run(b"at", &mut indices), 4);
        assert_eq!(&indices[..4], &[1, 2, 3, 5]);
        assert_eq!(run("東京".as_bytes(), &mut indices), usize::MAX);
        assert_eq!(run(b"", &mut indices), usize::MAX);
        assert_eq!(run(b"\0", &mut indices), usize::MAX);
        assert_eq!(indices[keys.len()], 99);
    }
}
