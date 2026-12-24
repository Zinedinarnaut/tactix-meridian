//! Per-snapshot bookmark membership. The host supplies process-local Swift
//! String hashes, so canonical equivalence is the same as String equality.
//! A hit is only a hint. The caller checks the original URL and scans on a
//! collision. No URL or pointer into the caller's storage is retained.
use std::{collections::HashMap, ptr, slice};

pub struct BookmarkIndex {
    first: HashMap<u64, usize>,
    count: usize,
}

/// # Safety
/// hashes lends count readable, aligned values for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_bookmarks_new(
    hashes: *const u64,
    count: usize,
) -> *mut BookmarkIndex {
    if hashes.is_null() || count == 0 || count > 100_000 {
        return ptr::null_mut();
    }
    let mut first = HashMap::with_capacity(count);
    let keys = unsafe { slice::from_raw_parts(hashes, count) };
    for (offset, &key) in keys.iter().enumerate() {
        first.entry(key).or_insert(offset);
    }
    Box::into_raw(Box::new(BookmarkIndex { first, count }))
}

/// # Safety
/// index is null or a live handle returned by atlas_bookmarks_new.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_bookmarks_find(index: *const BookmarkIndex, hash: u64) -> usize {
    match unsafe { index.as_ref() } {
        Some(index) => index.first.get(&hash).copied().unwrap_or(index.count),
        None => usize::MAX,
    }
}

/// # Safety
/// Free an exclusively owned live handle exactly once. Null is allowed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_bookmarks_free(index: *mut BookmarkIndex) {
    if !index.is_null() {
        drop(unsafe { Box::from_raw(index) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_offset_and_miss_are_distinct_even_with_duplicate_hashes() {
        let keys = [0, u64::MAX, 8, 8];
        unsafe {
            let index = atlas_bookmarks_new(keys.as_ptr(), keys.len());
            assert!(!index.is_null());
            assert_eq!(atlas_bookmarks_find(index, 0), 0);
            assert_eq!(atlas_bookmarks_find(index, u64::MAX), 1);
            assert_eq!(atlas_bookmarks_find(index, 8), 2);
            assert_eq!(atlas_bookmarks_find(index, 9), keys.len());
            atlas_bookmarks_free(index);
            assert!(atlas_bookmarks_new(keys.as_ptr(), 100_001).is_null());
            assert!(atlas_bookmarks_new(ptr::null(), 1).is_null());
            assert_eq!(atlas_bookmarks_find(ptr::null(), 0), usize::MAX);
            atlas_bookmarks_free(ptr::null_mut());
        }
    }
}
