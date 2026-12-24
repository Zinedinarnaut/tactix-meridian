//! Offline request matching and cosmetic rules for the Atlas Chromium host.
//! The Rust object is immutable after construction. adblock's single-thread
//! feature is disabled so a host can share it between CEF threads.
#![deny(unsafe_op_in_unsafe_fn)]

mod css;

use adblock::{Engine, FilterSet, request::Request};
use std::{
    ffi::c_char,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr, slice, str,
};

const LIST_LIMIT: usize = 16 * 1024 * 1024;
const URL_LIMIT: usize = 256 * 1024;
const TOKEN_LIMIT: usize = 64 * 1024;

#[repr(C)]
#[derive(Copy, Clone)]
pub struct AtlasShieldBytes {
    data: *const c_char,
    len: usize,
}

impl AtlasShieldBytes {
    // SAFETY: The caller guarantees each nonempty input is readable for
    // the duration of the borrow. None of the slices escape the FFI call.
    unsafe fn text(&self, limit: usize) -> Option<&str> {
        if self.len == 0 {
            return Some("");
        }
        if self.data.is_null() || self.len > limit {
            return None;
        }
        let bytes = unsafe { slice::from_raw_parts(self.data.cast(), self.len) };
        str::from_utf8(bytes).ok().filter(|s| !s.contains('\0'))
    }
}

pub struct AtlasShields {
    engine: Engine,
    generic: css::Generic,
}

impl AtlasShields {
    fn new(easylist: &str, privacy: &str) -> Option<Self> {
        let mut set = FilterSet::new(false);
        for list in [easylist, privacy] {
            if list.trim().is_empty() || list.len() > LIST_LIMIT {
                return None;
            }
            set.add_filter_list(list.to_owned(), Default::default());
        }
        // A shared set lets an exception in one list override a block in the other.
        let engine = Engine::new_with_filter_set(set);
        let generic = css::Generic::index(&engine, [easylist, privacy]);
        Some(Self { engine, generic })
    }

    fn check(&self, url: &str, source: &str, kind: &str, method: &str) -> Option<bool> {
        let request = Request::new(url, source, kind, method).ok()?;
        Some(self.engine.check_network_request(&request).should_block())
    }
}

fn guarded<T>(f: impl FnOnce() -> Option<T>) -> Option<T> {
    catch_unwind(AssertUnwindSafe(f)).ok().flatten()
}

/// # Safety
/// Pass two readable, immutable spans of trusted filter list data.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_shields_new(
    easylist: AtlasShieldBytes,
    privacy: AtlasShieldBytes,
) -> *mut AtlasShields {
    guarded(|| {
        let filters = AtlasShields::new(unsafe { easylist.text(LIST_LIMIT) }?, unsafe {
            privacy.text(LIST_LIMIT)
        }?)?;
        Some(Box::into_raw(Box::new(filters)))
    })
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// The engine must be null or live for this entire call. All nonempty
/// spans must be readable and remain immutable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_shields_check(
    engine: *const AtlasShields,
    url: AtlasShieldBytes,
    source: AtlasShieldBytes,
    kind: AtlasShieldBytes,
    method: AtlasShieldBytes,
) -> i32 {
    guarded(|| {
        let filters = unsafe { engine.as_ref() }?;
        filters
            .check(
                unsafe { url.text(URL_LIMIT) }?,
                unsafe { source.text(URL_LIMIT) }?,
                unsafe { kind.text(32) }?,
                unsafe { method.text(64) }?,
            )
            .map(i32::from)
    })
    .unwrap_or(-1)
}

/// # Safety
/// The engine must be null or live for this entire call. All nonempty spans
/// must be readable. Output must be writable for capacity bytes and disjoint
/// from the inputs. No retained references after this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_shields_css(
    engine: *const AtlasShields,
    url: AtlasShieldBytes,
    classes: AtlasShieldBytes,
    ids: AtlasShieldBytes,
    out: *mut c_char,
    capacity: usize,
) -> usize {
    if out.is_null() || capacity == 0 {
        return 0;
    }
    guarded(|| {
        let filters = unsafe { engine.as_ref() }?;
        let css = filters.styles(
            unsafe { url.text(URL_LIMIT) }?,
            unsafe { classes.text(TOKEN_LIMIT) }?,
            unsafe { ids.text(TOKEN_LIMIT) }?,
            capacity.min(512 * 1024),
        );
        unsafe { ptr::copy_nonoverlapping(css.as_ptr().cast(), out, css.len()) };
        Some(css.len())
    })
    .unwrap_or(0)
}

fn site(url: &str) -> Option<adblock::url_parser::RequestUrl> {
    let parsed = adblock::url_parser::parse_url(url)?;
    matches!(parsed.schema(), "http" | "https" | "ws" | "wss").then_some(parsed)
}

fn cross_site(url: &str, top: &str) -> Option<bool> {
    let request = site(url)?;
    let page = site(top)?;
    let secure = |scheme: &str| matches!(scheme, "https" | "wss");
    Some(
        secure(request.schema()) != secure(page.schema())
            || !request.domain().eq_ignore_ascii_case(page.domain()),
    )
}

/// # Safety
/// All nonempty spans must be readable for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_shields_cross_site(
    url: AtlasShieldBytes,
    top: AtlasShieldBytes,
) -> i32 {
    guarded(|| {
        cross_site(unsafe { url.text(URL_LIMIT) }?, unsafe {
            top.text(URL_LIMIT)
        }?)
        .map(i32::from)
    })
    .unwrap_or(-1)
}

/// # Safety
/// Supply null or the pointer from atlas_shields_new exactly once, after
/// all concurrent users have stopped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn atlas_shields_free(engine: *mut AtlasShields) {
    if !engine.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(engine) })));
    }
}

#[cfg(test)]
mod tests;
