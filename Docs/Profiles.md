# Browser profiles and Settings

Browser profiles separate website sign-ins, tabs, bookmarks, history, site visibility, assistant records, preferences and Meridian account sessions. Their names, icons and colors are local browser organization; a Meridian account is the optional online identity used for saved-site/history/tab sync.

## Create, edit and switch

On Mac, open the profile menu to choose a profile or **Manage profiles**. Open **Settings → Browser profiles** to create or edit a profile. Choosing a different profile opens it in another window, preserving the current window and its live pages. Multiple windows of the same profile share its website sessions and saved library; each window has its own live assistant conversation and browser-tool handler.

On iPhone, open the profile-picture menu beside the top address field, then Settings → Browser profiles. Create a profile with a name, icon and color; use the pencil button to edit it. Switching changes the visible browser context while retaining the other profile's live pages in memory. It does not reload an edited page or replay a submitted form to make the switch. iOS can still terminate an app under memory pressure; tabs restored after a later launch are not a guarantee that unsaved website edits survive termination.

There can be up to 20 local profiles. Profile names accept 1–40 characters. Profile deletion is not exposed in this release.

The original **Personal** profile retains its existing browser container, saved records, account session, picture and preferences. Renaming it does not change that identity or move its data. New profiles start with separate, empty website containers and saved libraries. Mac uses separate persistent Chromium request contexts; iPhone uses persistent WebKit stores identified by stable UUIDs. No cookies are copied from another profile or from Safari/Chrome.

## Local storage and private browsing

The profile registry is encrypted locally. New profiles use their own authenticated encrypted record scopes and preference suites. The vault's associated data binds each record to its profile and record name; copying a ciphertext file into another profile fails verification. Profiles reuse this installation's existing vault key without changing its Keychain identity. This protects Meridian-owned records; website caches, downloads and non-sensitive preferences remain outside the custom vault. See [Encryption.md](Encryption.md).

Each profile has separate in-memory private website storage. Private tabs are excluded from saved history, session restoration, account sync, page assistance and browser memories. On iPhone, switching profiles can retain that profile's private tabs in RAM; closing its last private tab resets its private website container. Private state is not restored after app termination. Private tab previews and search text are cleared when changing the visible regular/private tab space.

## Meridian accounts and sync

A Meridian account session is encrypted within its browser profile and bound to the configured HTTPS service origin. Signing into another browser profile does not copy its session or website cookies. Online registration accepts a username, name and password without a household invitation. Passwords remain transient. Uncertain refreshes are not replayed; pending sign-outs and canceled successful sign-ins retain encrypted revocation state until server confirmation. See [OnlineAccounts.md](OnlineAccounts.md).

Mac profiles default to automatic sync on sign-in. Meridian preserves existing sharing preferences, including previously disabled profiles. New iPhone profiles start with sync disabled. Signing in to the same account with sync enabled shares saved sites, history and tab links. Website sign-ins stay separate. Each local library binds to its first syncing account to prevent uploading a different person’s browsing data. See [BrowserSync.md](BrowserSync.md).

The browser-profile registry, local profile names/icons/colors and preference suites do not sync. Neither do cookies, website passwords, private tabs, assistant chats/notes or device vault keys. Account pictures and banners sync separately as Meridian account attributes. Profiles are local containers rather than a complete cloud-restored browser configuration.

The optional **Private Home connection** retains its LAN certificate pin and invitation-based household setup. It is separately scoped for each new browser profile; the original profile preserves its existing Home session. Public account sign-in does not copy or revoke Home credentials.

## Meridian account access

Sign-in and registration use Meridian's native username/password form. Dedicated Google sign-in, account-linking and Google website shortcuts have been removed from the Mac and iPhone interfaces. Existing Meridian accounts and linked identities are retained.

Google websites can still be opened normally in the selected browser profile, and Google remains an available search engine. Website cookies remain separate from the Meridian account session.

## Settings and local statistics

On Mac, press **⌘,** or choose **Settings** from the profile menu or command palette. Each browser window reuses its own Settings tab. Links to individual sections go straight there. **⌘W** returns to the previous tab or split view when it’s still open. Settings stays out of browsing history and synced tabs. From a private window, Settings opens in a regular Meridian window for the same profile.

On Mac, **Profile** shows the cover, avatar, decorations and local activity. **Privacy & data** contains Meridian account controls, passkeys and security keys, sync and the optional Private Home connection. **Browser profiles** manages separate browser identities. Phone Settings groups profile/account access, sync, import, private Home access, appearance/search, memory saver, assistant, writing and local data. Profile settings apply to the selected browser profile.

Select **History**, **Bookmarks**, **Chats** or **Memories** under **On this Mac**. The graphs show 7, 30 or 90 local calendar days. Chats use their last update. Totals count all records currently stored in this profile, including imports and synced records. History retains up to 3,000 entries. An unavailable store displays a dash.

## Profile pictures

On Mac, choose **Settings → Profile → Edit profile** or click your picture. Signed-out artwork belongs to the local profile and stays separate from an account’s artwork. On iPhone, tap the picture and choose Photos or Files. PNG, JPEG and HEIC still images and GIF/APNG animations are supported on both platforms. Playback honors Reduce Motion and the system animation preference, pauses when hidden, and uses bounded decoded thumbnails.

Imports are limited to 5 MB, 4,096 pixels per dimension, 120 frames and a 24-million-pixel canvas/frame budget. Unsupported, corrupt or excessive images preserve the existing picture. Removing a picture returns to generated initials and color. The source file stays unchanged.

Pictures are authenticated encrypted records scoped to the stable account ID within that browser profile. The original account's existing picture scope is preserved. There is no raw disk image cache or remote image URL. Pictures appear in each platform's top profile control and account page, as well as the Mac profile menu/sidebar. Private windows use their private-browsing symbol. The top phone picture opens the combined profile/browser menu; **View profile** opens the account page and **Settings** includes local browser-profile management.

## Profile banners

On Mac, open **Profile → Edit profile** to choose or change a banner. On iPhone, use **Edit banner** to choose from Photos or Files. Removing the banner restores the built-in graphite/mint artwork. Changing the cover leaves the profile picture untouched.

On Mac, choose a banner up to 100 MB and 100 megapixels, with neither side longer than 16,384 pixels. Meridian reads the image in the background. Files that exceed the shared profile limits (5 MB, 24 megapixels or 8,192 pixels per side) become smaller still images before encryption and sync. The iPhone picker and synced records keep those shared limits. Transparent artwork retains its alpha channel.

Both platforms accept up to 120 source frames and display a single orientation-correct preview up to 1,400 pixels, using the first frame of GIF/APNG files. A failed import keeps the previous banner. Meridian leaves the source file unchanged.

Banner records are encrypted separately from profile pictures, scoped to the current Meridian account and local browser profile. The iPhone also supports a local cover before sign-in; it stays separate from a later account's cover.

## Account appearance sync

Signing in to the same Meridian account syncs its picture and banner, including original animation bytes for pictures, between Mac and iPhone. This account appearance sync is independent of the saved-sites/history/tabs switch. The Profile page shows progress, errors, last sync and a manual **Sync profile** action. Foreground edits debounce for one second and check every 30 seconds; iPhone pauses in the background and resumes when active.

An existing local image seeds an empty account. A device joining an account that already has images downloads the accepted account appearance before enabling its image editors. Once that initial state is cached, editing remains available offline. Pending edits are encrypted before upload and retried with the same mutation ID after uncertain acknowledgements. Incoming downloads are journaled before changing the local image, so a crash between image and sync-state writes cannot turn a downloaded image into a fresh upload. Explicit simultaneous edits rebase against the accepted account revision; a stale cached image alone never becomes a new upload. Removing a picture or banner syncs a revisioned deletion. Open pickers and newer local edits are protected from an arriving remote image.

The account service stores two encrypted assets behind authenticated HTTPS, with no public media URLs. Local device keys are unchanged. These are server-side encrypted records rather than end-to-end encrypted shared-device keys. See [browser sync](BrowserSync.md) for the account data model.

## Mac window controls

The native controls keep their standard targets and behavior. Positions come from the actual 44-point header, with coordinate conversion for the native titlebar parents. Resize and backing changes trigger realignment; full-screen controls remain system-managed. Empty header areas provide window dragging without covering tabs or the address field.

See [verification notes](Verification/README.md) for build and isolation checks.
