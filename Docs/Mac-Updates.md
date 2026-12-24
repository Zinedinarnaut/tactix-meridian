# Mac update delivery

Meridian embeds Sparkle **2.10.0**, pinned in `Package.swift` and `Package.resolved`. A single application updater appears in the Meridian menu and Settings → General → Updates. Daily checks are optional; Sparkle's native confirmation handles downloading, installing and relaunching.

The signed app bundle pins `SUPublicEDKey` and an HTTPS `SUFeedURL`. It requires a signed appcast and verifies the Ed25519 archive signature before extraction. The signed-feed failure grace period is zero: an unsigned feed never becomes acceptable after an outage. System profiling and release-note JavaScript are disabled. Downloads described by the signed feed must use the configured release origin under `/v1/browser/updates/`.

## Operator steps

Resolve the pinned SDK, then initialize the signing key once:

```sh
swift package --disable-keychain resolve
python3 script/mac_updates.py init-key
```

The official Sparkle `generate_keys` tool stores its private key in the login Keychain, account `com.ziz.native-atlas.updates.ed25519`. The repository receives **only** `Resources/Updates/mac-ed25519.pub`. The script refuses implicit trust-key rotation. Keep the signing Mac secure and arrange a secure offline key backup using Sparkle's documented operator process; no release command exports the private key.

`script/build_and_run.sh` injects the feed origin from the existing signed account configuration, embeds Sparkle with its framework symlinks/helpers, then signs the complete application. `ATLAS_UPDATE_FEED_URL` may select a different HTTPS feed at build time; the path must remain `/v1/browser/updates/macos/appcast.xml`. This is a signed build setting, not a downloaded preference.

After building and signing a release, create an immutable public artifact folder:

```sh
python3 script/mac_updates.py publish \
  --app "dist/TACTIX Meridian.app" \
  --output dist/releases/macos-19 \
  --origin https://your-configured-account-origin.example
```

The folder contains the following files. The update service still uses the original `Atlas-` archive prefix for compatibility.

- `appcast.xml`, including Sparkle's embedded feed signature.
- `Atlas-19.zip`, signed with the matching Ed25519 update key.

The command verifies both signatures with Sparkle's official `sign_update`, checks the app's nested code signature, identity, version, feed origin and public trust key, then prints paths and a SHA-256 digest. It never uploads anything. Copy **only that public artifact folder** to the update host. Do not upload the source tree, Keychain data, `.private`, SDK or signing configuration. Existing output directories are never overwritten.

Serve the exact XML bytes at `/v1/browser/updates/macos/appcast.xml` and the archive at `/v1/browser/updates/macos/Atlas-19.zip`. Use `application/rss+xml` or `application/xml` for the feed and `application/zip` for the archive. No signature HTTP header or companion signature file is required. Do not reformat, minify, inject HTML or otherwise transform the signed feed. Keep artifacts immutable and atomically switch the published release folder.

Each release needs a higher numeric `CFBundleVersion`. The updater uses Sparkle's version comparison and rejects downgrades. Do not replace an already published archive under its existing filename.

## Distribution and migration

The current Apple Development certificate is adequate for this Mac's development and updater checks. Public macOS distribution additionally needs a Developer ID Application certificate, hardened runtime/CEF-compatible entitlements, notarization and a stapled ticket. An Ed25519 update signature does not substitute for those Apple distribution requirements. The publisher verifies code signing but does not claim notarization.

A temporary tunnel is not a permanent update endpoint. When the domain/VPS is ready, publish a bridge release while the old origin still works, signed with the same update key, and build it with the new HTTPS account/update origin. Preserve the old feed until installed clients have migrated. If the old tunnel disappears first, those clients need one manual installation of a build with the permanent origin. Never rotate the update signing key as part of moving hosts.

The updater installs through Sparkle's normal application termination/relaunch path. Meridian retains its existing acknowledged Chromium shutdown and encrypted browser storage. iPhone updates use Apple's installation/distribution channels; Sparkle is Mac-only.

## Verification

```sh
swift test --filter MacUpdatePolicyTests
python3 script/test_mac_updates.py
python3 script/test_mac_update_signatures.py
```

The trust tests cover HTTPS and origin restrictions, invalid keys, weakened signature settings, immutable publication and refused key rotation. The signature integration test builds a disposable fixture, signs it with an ephemeral test key held in memory, verifies the generated feed/archive with Sparkle, and confirms both reject same-length tampering. It never accesses the production Keychain key or installs an application. Before a public release, verify a signed update from the prior installed build and its preserved profiles/data on a separate test installation, then check Gatekeeper/notarization on a clean Mac.

Official references: [Sparkle setup](https://sparkle-project.org/documentation/), [publishing](https://sparkle-project.org/documentation/publishing/), [customization and signed feeds](https://sparkle-project.org/documentation/customization/), [2.10.0 release](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.0).
