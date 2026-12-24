# Meridian local data encryption

Meridian encrypts its own bookmarks, browsing history, site visibility choices, saved tabs, assistant configuration (including site privacy settings), assistant conversations, saved browser notes, profile pictures, profile banners, and household Home API session as authenticated AES-256-GCM records. Each write uses a new random nonce. The authentication context binds the format version and record name, so exchanging bookmark/history files does not produce valid data.

The 256-bit random key is stored in Keychain under the stable `com.ziz.native-atlas.encrypted-vault` service. It is never stored in source, environment variables, preference files, or logs. The app's existing bundle identifier and data directories remain stable across the display-name change.

## Keychain behavior on macOS and iOS

The current macOS development build explicitly uses the **file-based login Keychain**. Its protection is the login Keychain's encryption and access control; it does not have a `ThisDeviceOnly` accessibility-class guarantee. File-based macOS Keychain ignores those iOS-style accessibility attributes, so the compatibility mode omits that attribute rather than claiming otherwise. It does not request iCloud synchronization.

The shared core also has an explicit **data protection Keychain** mode. This is the default on iOS and can be selected by a properly signed/authorized macOS app. That mode uses `kSecUseDataProtectionKeychain = true` and `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. It never silently falls back to the login Keychain. Switching an existing installation's mode would require an intentional key migration; it is not done automatically here.

Synchronous vault reads and writes never contact the real Keychain while its key is uncached. They report a locked state and preserve their files. After the first window is visible, `EncryptedVault.unlock()` performs the native key operation on a background task; concurrent windows share that operation, and callers reload their stores after success. Closing the initiating window does not discard a granted key. Legacy macOS Keychain calls can block even when authentication-UI flags request failure, so startup responsiveness comes from this explicit background-only policy rather than relying on those flags. A changed ad-hoc development signature can need another native Keychain approval. The app does not broaden keychain access lists or substitute a mock key.

## Optional Groq credential

After successful model validation, Meridian saves the Groq key in a separate encrypted profile record (\`assistant-groq-credential\`). It does not write the key into defaults, the chat archive, account sync or a build setting. The assistant reads it for the authorization header of direct Groq requests. Removing it from Meridian does not revoke external copies. See [Assistant settings](Assistant.md) for cloud data handling and revocation.

## Record files and migration

Files remain under `~/Library/Application Support/NativeAtlas/Encrypted` to preserve the existing installation's location. The encrypted directory is owner-only (`0700`), and files are owner-readable/writable (`0600`). Writes use a unique temporary file in the same directory, flush it, compare its ciphertext bytes with the intended buffer, and atomically rename it. After that rename, the vault reopens the final record and decrypts/authenticates it before reporting success or deleting any legacy plaintext. The conditional iOS file-writing path also requests complete file protection.

Legacy JSON and assistant preference data are decoded in memory, encrypted, read back and authenticated, and only then removed from their old locations. An existing encrypted record is authoritative. Authentication failures never cause a plaintext fallback, a fresh key, an automatic reset, or deletion of the damaged record. A differing leftover plaintext copy is also retained as an encrypted legacy copy before plaintext cleanup.

Library writes are blocked after a failed load, so unavailable history or bookmarks cannot be overwritten by empty defaults. Privacy checks fail closed when site visibility could not be loaded. An initially locked browser session is restored after unlock before the current window can overwrite it.

Deleting plaintext files is ordinary filesystem deletion, not a promise of forensic erasure on APFS, SSDs, snapshots, backups, or synchronized copies. Keep existing backups protected separately. Losing the original keychain key prevents recovery of these encrypted records; Meridian deliberately does not generate a replacement when ciphertext already exists.

## Scope

The Home account record contains the pinned local endpoint and session tokens, never the user's password. Refresh credentials rotate; the client persists a refresh intent before sending the request so a lost response cannot trigger automatic token reuse. An offline sign-out clears active access locally and retains only the pending revocation until the Home API confirms it. The Home API stores Argon2id password hashes and hashed session credentials in local PostgreSQL, with bounded expiring checks in Redis. These local services do not provide browser sync or end-to-end encryption for the central database; existing encrypted module credentials remain encrypted during migration.

This vault protects Meridian's application records at rest. Chromium's cookies continue to use its existing, independent Safe Storage key and profile. Those service/account names and cookie keys are unchanged. Website caches, downloaded files, exported bookmarks, memory while the app is running, non-sensitive appearance preferences, and OS-level backups are outside this custom vault. This is not whole-profile or end-to-end encryption.

The iPhone browser uses the same Foundation, CryptoKit and Security core with data-protection Keychain mode and complete file protection. Its sandbox, keys and records are separate from the Mac browser. Private WebKit website data stays in a separate nonpersistent store; normal WebKit website data is managed by the system and is outside this custom vault. Cross-device synchronization and key recovery are not added by the phone target.

## Verification

`./script/test_encrypted_vault.sh` compiles an isolated library harness, never the browser app. It uses generated fixtures, temporary directories, and injected memory key stores. It checks round trips, random nonces, permissions, wrong keys, changed tags/headers/truncated ciphertext, record-name swapping, migration read-back ordering, failed writes/read-backs, malformed legacy data, locked recovery, absent-key preservation, and library identity/privacy/session preservation. Browser tests also inject temporary encrypted libraries rather than touching production storage.

Primary references:

- [Apple CryptoKit: AES.GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm)
- [Apple: Storing CryptoKit keys in Keychain](https://developer.apple.com/documentation/cryptokit/storing-cryptokit-keys-in-the-keychain)
- [Apple TN3137: macOS keychain implementations and access control](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
- [Apple: Keychain accessibility attribute](https://developer.apple.com/documentation/security/ksecattraccessible)
