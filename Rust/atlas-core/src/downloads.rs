//! Per-window transfer ledger. The browser owns file metadata and controls.
//! Number rows from the oldest entry so a new download never shifts an index.
use std::collections::{BTreeSet, HashMap};

#[derive(Default)]
pub struct Downloads {
    by_id: HashMap<i64, usize>,
    active: BTreeSet<usize>,
}

impl Downloads {
    fn upsert(&mut self, id: i64, complete: bool, canceled: bool, interrupted: bool) -> usize {
        let next = self.by_id.len();
        let offset = *self.by_id.entry(id).or_insert(next);
        // A pause can be resumed and must keep its tab awake. Chromium may
        // also reuse an ID after a host restart, so terminal state can change.
        if complete || canceled || interrupted {
            self.active.remove(&offset);
        } else {
            self.active.insert(offset);
        }
        offset
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn atlas_downloads_new() -> *mut Downloads {
    Box::into_raw(Box::<Downloads>::default())
}

/// # Safety
/// Free an exclusively owned live ledger once. Null is allowed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_downloads_free(index: *mut Downloads) {
    if !index.is_null() {
        drop(unsafe { Box::from_raw(index) });
    }
}

/// # Safety
/// Provide an exclusively owned live ledger and one disjoint writable count.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_downloads_upsert(
    index: *mut Downloads,
    count: usize,
    id: i64,
    complete: bool,
    canceled: bool,
    interrupted: bool,
    active_count: *mut usize,
) -> usize {
    let Some(index) = (unsafe { index.as_mut() }) else {
        return usize::MAX;
    };
    if active_count.is_null() || index.by_id.len() != count {
        return usize::MAX;
    }
    let offset = index.upsert(id, complete, canceled, interrupted);
    unsafe { active_count.write(index.active.len()) };
    offset
}

/// # Safety
/// Provide a live immutable ledger and a disjoint writable buffer of capacity
/// offsets. An empty ledger needs no storage.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_downloads_active(
    index: *const Downloads,
    offsets: *mut usize,
    capacity: usize,
) -> usize {
    let Some(index) = (unsafe { index.as_ref() }) else {
        return usize::MAX;
    };
    if index.active.len() != capacity || (capacity != 0 && offsets.is_null()) {
        return usize::MAX;
    }
    for (i, &offset) in index.active.iter().rev().enumerate() {
        unsafe { offsets.add(i).write(offset) };
    }
    capacity
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn terminal_flags_and_id_reuse_preserve_order() {
        let mut ledger = Downloads::default();
        for flags in 0..8 {
            assert_eq!(
                ledger.upsert(flags, flags & 1 != 0, flags & 2 != 0, flags & 4 != 0),
                flags as usize
            );
        }
        assert_eq!(ledger.active.len(), 1);
        assert_eq!(ledger.upsert(3, false, false, false), 3);
        let mut out = [usize::MAX; 2];
        unsafe {
            assert_eq!(atlas_downloads_active(&ledger, out.as_mut_ptr(), 2), 2);
        }
        assert_eq!(out, [3, 0]);
    }

    #[test]
    fn stale_buffers_fail_without_mutation() {
        let mut index = Downloads::default();
        let mut value = 99;
        unsafe {
            assert_eq!(
                atlas_downloads_upsert(&mut index, 1, 42, false, false, false, &mut value),
                usize::MAX
            );
            assert!(index.by_id.is_empty());
            assert_eq!(atlas_downloads_active(&index, &mut value, 1), usize::MAX);
            assert_eq!(value, 99);
            assert_eq!(atlas_downloads_active(&index, std::ptr::null_mut(), 0), 0);
        }
    }
}
