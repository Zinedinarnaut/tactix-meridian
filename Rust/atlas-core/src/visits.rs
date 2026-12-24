//! Merge validated visit operations using an ordered index of source offsets.
//! Titles, URLs, vault access and explicit deletion intents stay in the host.

use std::{cmp::Ordering, slice};

const LIMIT: usize = 3_000;

#[repr(C)]
pub struct VisitRow {
    id: [u8; 16],
    seconds: f64,
    removed: u8,
}

fn merge(rows: &[VisitRow], saved: usize) -> Vec<usize> {
    let mut order: Vec<_> = (0..saved).collect();
    // A stable sort preserves source order when timestamps tie. Delay the
    // first trim until after the first change, including for older imports.
    order.sort_by(|&a, &b| {
        rows[b]
            .seconds
            .partial_cmp(&rows[a].seconds)
            .unwrap_or(Ordering::Equal)
    });
    for (offset, change) in rows.iter().enumerate().skip(saved) {
        // Preserve unrelated repeats, including visits to the same URL. An
        // update replaces *all* old copies of just that visit ID.
        order.retain(|&i| rows[i].id != change.id);
        if change.removed == 0 {
            // Inserting before ties reproduces prepend + stable sort.
            let at = order.partition_point(|&i| rows[i].seconds > change.seconds);
            order.insert(at, offset);
        }
        // Applying this only at the end could revive an evicted visit after
        // a subsequent deletion in the same batch.
        order.truncate(LIMIT);
    }
    order
}

/// # Safety
/// Supply disjoint, aligned buffers for `count` readable rows and `capacity`
/// writable offsets for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_merge_visits(
    rows: *const VisitRow,
    count: usize,
    saved: usize,
    output: *mut usize,
    capacity: usize,
) -> usize {
    if rows.is_null()
        || output.is_null()
        || saved >= count
        || count > isize::MAX as usize / size_of::<VisitRow>()
        || capacity < count.min(LIMIT)
    {
        return usize::MAX;
    }
    let rows = unsafe { slice::from_raw_parts(rows, count) };
    if rows.iter().enumerate().any(|(i, row)| {
        !row.seconds.is_finite() || row.removed > 1 || (i < saved && row.removed != 0)
    }) {
        return usize::MAX;
    }
    let order = merge(rows, saved);
    unsafe { output.copy_from_nonoverlapping(order.as_ptr(), order.len()) };
    order.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn visit(id: u128, time: f64) -> VisitRow {
        VisitRow {
            id: id.to_ne_bytes(),
            seconds: time,
            removed: 0,
        }
    }

    fn remove(id: u128) -> VisitRow {
        VisitRow {
            removed: 1,
            ..visit(id, 0.0)
        }
    }

    #[test]
    fn ties_keep_old_order_but_prefer_latest_change() {
        let rows = [
            visit(1, 0.0),
            visit(2, 10.0),
            visit(3, -0.0),
            visit(2, 5.0),
            visit(4, 0.0),
            visit(2, 0.0),
            remove(4),
            visit(4, 0.0),
        ];
        assert_eq!(merge(&rows, 4), [7, 5, 0, 2]);
    }

    #[test]
    fn trims_each_step_and_never_before_the_first_change() {
        let mut rows: Vec<_> = (0..=LIMIT).map(|i| visit(i as u128, i as f64)).collect();
        rows.push(remove(LIMIT as u128));
        let saved = LIMIT + 1;
        assert_eq!(merge(&rows, saved).last(), Some(&0));
        rows.push(visit(5000, 10000.0));
        rows.push(remove(5000));
        let result = merge(&rows, saved);
        assert_eq!(result.len(), LIMIT - 1);
        assert_eq!(result.last(), Some(&1));
    }

    #[test]
    fn refuses_invalid_inputs_without_touching_output() {
        let mut offsets = [usize::MAX; 3];
        let rows = [visit(1, 1.0), remove(1), visit(2, f64::NAN)];
        for (count, saved, capacity) in [(2, 1, 1), (3, 1, 3), (2, 2, 3), (3, 2, 3)] {
            let n = unsafe {
                atlas_merge_visits(rows.as_ptr(), count, saved, offsets.as_mut_ptr(), capacity)
            };
            assert_eq!(n, usize::MAX);
            assert_eq!(offsets, [usize::MAX; 3]);
        }
        let n = unsafe { atlas_merge_visits(rows.as_ptr(), 2, 1, offsets.as_mut_ptr(), 3) };
        assert_eq!(n, 0);
        assert_eq!(offsets, [usize::MAX; 3]);
    }
}
