# TACTIX Meridian session policy for the Pi

The [standalone account service](../../Rust/atlas-accounts/README.md) already includes the session policy. Skip this patch for that crate.

This historical patch targets the original combined Rust service from the 0.16 Pi deployment. Apply it to a **fresh copy** of that source, including `Services/Gate/router_routes.json`, the Rust lockfile, and the shared modules. The original deployment tarball omitted the Gate file that the Rust compiler embeds. Use the matching deployment source copy.

The base files are identified by these SHA-256 digests.

| Base file in Services/Roblox/src | SHA-256 |
| --- | --- |
| auth.rs | `978e7d3a01cf83e3c505c6d714a5f7c27a051c59f781ae50c1a8b56dc4fd56c8` |
| passkeys.rs | `54189b84eaaefcb9b60588d61e644ff2d65daf5a6705437660eeafbe38c10cd7` |

Copy this folder to `pi` at the root of that working copy. From the working copy, use an unprivileged user with Rust, PostgreSQL 18, Redis, and Python 3.11 or newer.

```sh
set -eu
umask 077
patch --dry-run -d Services/Roblox -p1 < pi/atlas-sessions.patch
patch -d Services/Roblox -p1 < pi/atlas-sessions.patch
cp pi/session_policy.rs Services/Roblox/src/session_policy.rs
rustc --edition 2024 --test pi/session_policy.rs -o policy-tests
./policy-tests
export CARGO_TARGET_DIR="$PWD/target" CARGO_PROFILE_RELEASE_LTO=false
cargo build --locked -j 3 --manifest-path Services/Roblox/Cargo.toml --release --bin rbos
cp target/release/rbos ./rbos
python3 pi/test_session_delivery.py
```

The integration test launches disposable loopback servers on dynamically assigned ports. It creates its own password, temporary configuration and empty database. It exercises the public accounts mode with a synthetic identity. The live accounts configuration, service and database are outside the test.

The policy uses the existing session creation and expiry columns. On valid rotation, the session and new token receive the same deadline. Existing sessions can renew within their original validity window. Disabled users, revocation, token reuse detection and the existing Home policy remain enforced. No schema change, account reset or bulk extension of old records is needed.

For rollout, preserve the previous binary and the original service configuration, including all encryption keys. Check the old and new hashes, install the validated binary atomically and let the old service drain in-flight requests on SIGINT before restarting it. Check the running executable hash, public health endpoint, unauthenticated rejection and aggregate database counts. The previous binary is sufficient for application rollback. It honors deadlines already recorded in PostgreSQL.
