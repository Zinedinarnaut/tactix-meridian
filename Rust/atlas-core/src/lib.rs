//! Single native library for Atlas clients. One Rust runtime for all C ABIs.
pub use atlas_search;
mod bookmarks;
#[cfg(unix)]
mod commit;
mod downloads;
mod history;
mod policy;
mod request;
mod rig;
mod session;
mod stream;
mod sync;
mod tabs;
mod visits;
