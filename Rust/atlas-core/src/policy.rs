//! Stateless Dot decisions. The host retains keys, wall-clock calendar math,
//! permission checks on external calls and the durable claim before dispatch.
use std::{collections::HashSet, slice, str};

/// # Safety
/// The caller lends an aligned, readable array of `count` doubles for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_next_job(times: *const f64, count: usize) -> usize {
    if times.is_null() || count > 32 {
        return usize::MAX;
    }
    // SAFETY: the caller supplies a borrowed array with at most 32 entries.
    let times = unsafe { slice::from_raw_parts(times, count) };
    let mut earliest = f64::INFINITY;
    let mut next = usize::MAX;
    for (i, &time) in times.iter().enumerate() {
        if time.is_finite() && time < earliest {
            next = i;
            earliest = time;
        }
    }
    next
}

#[repr(u8)]
#[derive(Debug, PartialEq)]
pub enum Claim {
    Deny = 0,
    Pause = 1,
    Advance = 2,
    Keep = 3,
}

/// A manual run can precede its scheduled time. Only local reminders and
/// calculator jobs may proceed without matching the scheduled provider.
#[unsafe(no_mangle)]
pub extern "C" fn atlas_dot_claim(
    now: f64,
    due: f64,
    once: bool,
    local: bool,
    same_provider: bool,
    cloud: bool,
    same_key: bool,
) -> Claim {
    if !now.is_finite() || !due.is_finite() || (!local && (!same_provider || (cloud && !same_key)))
    {
        Claim::Deny
    } else if once {
        Claim::Pause
    } else if due <= now {
        Claim::Advance
    } else {
        Claim::Keep
    }
}

/// # Safety
/// Caller lends `length` readable bytes and a non-overlapping writable
/// buffer for three aligned usize values. Neither buffer is retained.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_dot_rank_notes(
    text: *const u8,
    length: usize,
    output: *mut usize,
) -> usize {
    // 6 KB question + 50 x 1 KB notes, allowing for Unicode expansion.
    if text.is_null() || output.is_null() || length > 256 * 1024 {
        return 0;
    }
    // SAFETY: input is borrowed and bounded above.
    let Ok(input) = str::from_utf8(unsafe { slice::from_raw_parts(text, length) }) else {
        return 0;
    };
    let mut rows = input.split('\n');
    let query: HashSet<_> = rows
        .next()
        .unwrap_or_default()
        .split_ascii_whitespace()
        .collect();
    let mut ranked = Vec::with_capacity(50);
    for (i, row) in rows.enumerate() {
        if i >= 50 {
            return 0;
        }
        // Repeating the same word in a note must not boost its score.
        let hits: HashSet<_> = row
            .split_ascii_whitespace()
            .filter(|word| query.contains(word))
            .collect();
        if !hits.is_empty() {
            ranked.push((hits.len(), i));
        }
    }
    // Use recency only to break ties between relevant notes.
    ranked.sort_unstable_by(|a, b| b.cmp(a));
    // SAFETY: output is borrowed for three indices and cannot alias input.
    let output = unsafe { slice::from_raw_parts_mut(output, 3) };
    for (slot, &(_, index)) in output.iter_mut().zip(&ranked) {
        *slot = index;
    }
    ranked.len().min(3)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn next_preserves_order_and_skips_invalid_or_paused() {
        let dates = [f64::NAN, f64::INFINITY, 10.0, -1.0, -1.0];
        // SAFETY: subslices fit the borrowed array. Null input is rejected before dereference.
        unsafe {
            assert_eq!(atlas_dot_next_job(dates.as_ptr(), dates.len()), 3);
            assert_eq!(atlas_dot_next_job(dates.as_ptr(), 2), usize::MAX);
            assert_eq!(atlas_dot_next_job(std::ptr::null(), 0), usize::MAX);
        }
    }

    #[test]
    fn claims_respect_credentials_and_manual_runs() {
        use Claim::*;
        let claim = atlas_dot_claim;
        assert_eq!(claim(10., 9., false, false, false, false, true), Deny);
        assert_eq!(claim(10., 9., false, false, true, true, false), Deny);
        assert_eq!(claim(10., 9., true, true, false, true, false), Pause);
        assert_eq!(claim(10., 10., false, false, true, true, true), Advance);
        assert_eq!(claim(10., 11., false, false, true, false, false), Keep);
    }

    fn rank(input: &[u8]) -> Vec<usize> {
        let mut indices = [usize::MAX; 3];
        // SAFETY: both arrays are live and distinct.
        let written =
            unsafe { atlas_dot_rank_notes(input.as_ptr(), input.len(), indices.as_mut_ptr()) };
        indices[..written].to_vec()
    }

    #[test]
    fn ranks_distinct_matches_then_recency() {
        assert_eq!(
            rank("café tea\ncafé tea\ntea tea tea\nlemon\ntea".as_bytes()),
            [0, 3, 1]
        );
        assert!(rank(b"\n\n\n\n").is_empty());
        assert!(rank(b"q\nonly").is_empty());
        assert_eq!(rank(b"tea\ncoffee\ntea\nonly"), [1]);
        assert!(rank(&[0xff]).is_empty());
        assert!(rank(&[b'\n'; 51]).is_empty());
    }
}
