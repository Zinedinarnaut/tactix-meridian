//! Per-window tab plans only. The client owns the tabs, session and renderers.
use std::slice;

/// # Safety
/// Caller provides count readable bytes and a disjoint, initialized writable
/// array of count aligned usize values, both valid for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_tabs_pinned_first(
    pinned: *const u8,
    count: usize,
    order: *mut usize,
) -> bool {
    if count == 0 {
        return true;
    }
    if pinned.is_null() || order.is_null() || count > isize::MAX as usize / size_of::<usize>() {
        return false;
    }
    let pinned = unsafe { slice::from_raw_parts(pinned, count) };
    let order = unsafe { slice::from_raw_parts_mut(order, count) };
    // Fill the pin group from the front and the rest from the back.
    // Reverse the latter once so both groups keep their original order.
    let (mut first, mut last) = (0, count);
    for (i, flag) in pinned.iter().enumerate() {
        match flag {
            1 => {
                order[first] = i;
                first += 1;
            }
            0 => {
                last -= 1;
                order[last] = i;
            }
            _ => return false,
        }
    }
    order[last..].reverse();
    true
}

/// # Safety
/// The host lends count aligned readable timestamps and a disjoint, initialized
/// writable array of count aligned usize values for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_tabs_inactive(
    last_active: *const f64,
    count: usize,
    now: f64,
    interval: f64,
    positions: *mut usize,
) -> usize {
    if count == 0 {
        return 0;
    }
    if last_active.is_null()
        || positions.is_null()
        || count > isize::MAX as usize / size_of::<f64>().max(size_of::<usize>())
        || !now.is_finite()
        || !interval.is_finite()
        || interval <= 0.0
    {
        return usize::MAX;
    }
    let times = unsafe { slice::from_raw_parts(last_active, count) };
    let output = unsafe { slice::from_raw_parts_mut(positions, count) };
    let mut used = 0;
    for (i, &time) in times.iter().enumerate() {
        if time.is_finite() && now - time >= interval {
            output[used] = i;
            used += 1;
        }
    }
    used
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stable_partition_preserves_every_tab_for_every_ten_tab_strip() {
        for bits in 0..1024 {
            let pinned = std::array::from_fn::<u8, 10, _>(|i| ((bits >> i) & 1) as u8);
            let mut order = [usize::MAX; 10];
            assert!(unsafe {
                atlas_tabs_pinned_first(pinned.as_ptr(), pinned.len(), order.as_mut_ptr())
            });
            let mut reference: Vec<usize> = (0..10).collect();
            reference.sort_by_key(|&i| pinned[i] == 0);
            assert_eq!(&order[..], reference);
        }
    }

    #[test]
    fn idle_boundary_includes_exact_threshold_and_skips_sleeping_or_invalid_times() {
        let times = [
            100.,
            f64::INFINITY,
            50.,
            f64::NAN,
            100.01,
            1200.,
            f64::NEG_INFINITY,
        ];
        let mut ids = [usize::MAX; 7];
        let n = unsafe {
            atlas_tabs_inactive(times.as_ptr(), times.len(), 1000., 900., ids.as_mut_ptr())
        };
        assert_eq!(&ids[..n], &[0, 2]);
    }

    #[test]
    fn invalid_inputs_never_produce_a_plan() {
        let mut out = [0];
        unsafe {
            assert!(!atlas_tabs_pinned_first([2].as_ptr(), 1, out.as_mut_ptr()));
            assert!(!atlas_tabs_pinned_first(
                std::ptr::null(),
                1,
                out.as_mut_ptr()
            ));
            assert_eq!(
                atlas_tabs_inactive([10.].as_ptr(), 1, 1000., 0., out.as_mut_ptr()),
                usize::MAX
            );
            assert_eq!(
                atlas_tabs_inactive(std::ptr::null(), 1, 1000., 900., out.as_mut_ptr()),
                usize::MAX
            );
        }
    }
}
