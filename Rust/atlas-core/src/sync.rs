//! Outbound browser sync. Swift owns the vault, payloads, and pending requests.
//! Return a permutation of the eligible rows, leaving all inputs untouched.

const TAB: u8 = 2;
const CURRENT: u8 = 0;
const EXPLICIT_DELETE: u8 = 1;
const CACHED_TAB: u8 = 2;

#[repr(C)]
#[derive(Default)]
pub struct SyncRow {
    id: [u8; 16],
    kind: u8,
    source: u8,
    deletion_pending: bool,
    previous_live: bool,
    payload_equal: bool,
    local_device: bool,
    observed: bool,
    present: bool,
}

impl SyncRow {
    fn eligible(&self) -> Option<bool> {
        if self.kind > TAB {
            return None;
        }
        match self.source {
            CURRENT => Some(!self.deletion_pending && (!self.previous_live || !self.payload_equal)),
            // Absence due to local capacity eviction is never a site deletion.
            EXPLICIT_DELETE => Some(self.kind != TAB),
            CACHED_TAB if self.kind == TAB => {
                Some(self.previous_live && self.local_device && self.observed && !self.present)
            }
            _ => None,
        }
    }
}

fn plan(rows: &[SyncRow], indices: &mut [usize]) -> Option<usize> {
    let mut used = 0;
    for (index, row) in rows.iter().enumerate() {
        if row.eligible()? {
            *indices.get_mut(used)? = index;
            used += 1;
        }
    }
    // Preserve the three wire phases and the exact order within each phase.
    // For a fixed-width lowercase UUID, raw bytes and canonical text sort alike.
    indices[..used].sort_unstable_by_key(|&index| {
        let row = &rows[index];
        (row.source, row.kind, row.id, index)
    });
    Some(used)
}

/// # Safety
/// For nonzero count, rows must be a readable array of count valid SyncRows.
/// Indices must be a writable, initialized array of at least capacity elements,
/// disjoint from rows. Both buffers must remain valid for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_sync_plan_mutations(
    rows: *const SyncRow,
    count: usize,
    indices: *mut usize,
    capacity: usize,
) -> usize {
    if count == 0 {
        return 0;
    }
    if rows.is_null()
        || indices.is_null()
        || count > capacity
        || count > isize::MAX as usize / size_of::<SyncRow>()
        || count > isize::MAX as usize / size_of::<usize>()
    {
        return usize::MAX;
    }
    let input = unsafe { std::slice::from_raw_parts(rows, count) };
    let output = unsafe { std::slice::from_raw_parts_mut(indices, count) };
    plan(input, output).unwrap_or(usize::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_phase_has_canonical_kind_then_uuid_order() {
        let current = |kind, id| SyncRow {
            kind,
            id: [id; 16],
            ..Default::default()
        };
        let rows = [
            SyncRow {
                source: CACHED_TAB,
                observed: true,
                local_device: true,
                previous_live: true,
                ..current(TAB, 0)
            },
            SyncRow {
                source: EXPLICIT_DELETE,
                ..current(1, 0)
            },
            current(TAB, 1),
            current(0, 245),
            current(1, 1),
            current(0, 1),
            SyncRow {
                source: EXPLICIT_DELETE,
                ..current(0, 1)
            },
        ];
        let mut indices = [0; 7];
        assert_eq!(plan(&rows, &mut indices), Some(7));
        assert_eq!(indices, [5, 3, 4, 2, 6, 1, 0]);
    }

    #[test]
    fn never_close_foreign_unobserved_deleted_or_open_tabs() {
        for bits in 0..16 {
            let row = SyncRow {
                source: CACHED_TAB,
                kind: TAB,
                previous_live: bits & 1 != 0,
                local_device: bits & 2 != 0,
                observed: bits & 4 != 0,
                present: bits & 8 != 0,
                ..Default::default()
            };
            assert_eq!(row.eligible(), Some(bits == 7));
        }
        let row = SyncRow {
            source: EXPLICIT_DELETE,
            kind: TAB,
            ..Default::default()
        };
        assert_eq!(row.eligible(), Some(false));
    }

    #[test]
    fn deletion_intent_beats_an_outgoing_edit() {
        for bits in 0..8 {
            let row = SyncRow {
                deletion_pending: bits & 1 != 0,
                previous_live: bits & 2 != 0,
                payload_equal: bits & 4 != 0,
                ..Default::default()
            };
            assert_eq!(row.eligible(), Some(matches!(bits, 0 | 2 | 4)));
        }
    }

    #[test]
    fn bridge_reports_invalid_metadata_and_never_truncates() {
        let mut output = [77];
        let row = SyncRow {
            kind: 3,
            ..Default::default()
        };
        unsafe {
            assert_eq!(
                atlas_sync_plan_mutations(&row, 1, output.as_mut_ptr(), 1),
                usize::MAX
            );
            assert_eq!(
                atlas_sync_plan_mutations(&row, 1, output.as_mut_ptr(), 0),
                usize::MAX
            );
            assert_eq!(
                atlas_sync_plan_mutations(std::ptr::null(), 0, std::ptr::null_mut(), 0),
                0
            );
        }
        assert_eq!(output, [77]);
    }
}
