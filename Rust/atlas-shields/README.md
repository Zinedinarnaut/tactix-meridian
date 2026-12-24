# Shields

The Chromium host calls this Rust static library through
[`include/atlas_shields.h`](include/atlas_shields.h). It supplies the bundled
EasyList and EasyPrivacy text once and keeps the engine alive across requests.
Brave's adblock engine evaluates both lists together so exceptions work across
lists. Matching is local. The library has no network or browsing history store.

* Pass the full resource URL, initiating document URL, resource type and method
  to the request check. The caller decides how to handle errors and exclusions.
* Use the top-level page URL for cookie site comparisons. The comparison
  includes the scheme and private public suffix entries such as `github.io`.
* Use a 512 KiB buffer for cosmetic CSS. With no DOM tokens, the engine
  includes generic class and ID rules indexed at load time. Explicit tokens
  narrow this set. Site exceptions apply in both modes. The output consists
  of complete hide rules. Scriptlets, custom style actions and redirect
  resources are outside the scope of this interface.

## Verification

Run from this directory with the repository's `Resources/Shields` files present.
The tests use local list data and make no requests to the example URLs.

```sh
cargo fmt --check
cargo clippy --release --locked --all-targets -- -D warnings
cargo test --release --locked -- --nocapture
cargo build --release --locked
```

After changing dependencies, check the source URLs and versions in `NOTICE`,
refresh `LICENSE.adblock` from the pinned crate if necessary and regenerate
the Mac dependency notices with `python3 -B notices.py` after fetching crates.
The filter lists have their own notices under `Resources/Shields`.
