# TACTIX Meridian browser guide

[Build and run](../README.md#build-and-run) · [Set up services](Credentials.md) · [Keyboard shortcuts](#keyboard-shortcuts)

## Make TACTIX Meridian your default browser on Mac

Open **Settings → General → Default browser → Make Default** and confirm in macOS. Meridian accepts HTTP and HTTPS links and can open HTML and XHTML documents from Finder. Installation preserves your current default browser choice.

## Chromium process isolation on Mac

The regular `dist/TACTIX Meridian.app` uses a bundled XPC service for Chromium. The SwiftUI and AppKit interface presents pages using IOSurface and Metal. The browser keeps its existing profile directories, website data, encrypted library, Keychain names, account configuration and signed updates.

Use `./script/build_and_run.sh --stage` to build and verify without quitting Meridian. When ready to restart, `./script/build_and_run.sh --install` installs that staged build and checks both running processes. Save forms, finish downloads and close private work first. The first in-process to XPC upgrade takes a verified rollback copy after a normal quit. See [architecture and recovery](IsolatedChromium.md) and [verification](Verification/IsolatedChromium.md).

## Mesh Encrypted Network on Mac

[How MEN works](MEN-Overview.md) · [Detailed routing diagram](MEN-Route.svg)

[Mesh Encrypted Network (MEN)](MEN.md) routes supported Chromium, Dot, remote agent and account requests through paired private gateways. The [Rust transport](../Rust/atlas-men) assigns independent keys and connections to each traffic class. Pair a gateway before enabling **Settings → Browsing → Private network → Mesh Encrypted Network**, then restart Meridian. The switch defaults to off.

With MEN enabled, [Shields](MEN.md#ads-and-trackers) blocks known ads and trackers and limits cross-site cookies automatically. Open site information to see the page’s blocked request count. See the [nine-project integration review](Verification/AtlasIntegrations.md) for engine selection and Dot recommendations.

[Zero](../Rust/atlas-zero/README.md) verifies and interprets small ARM64 programs in Rust. It ships with a [project CLI](../Rust/atlas-zero/PROJECTS.md) for testing edits and rolling back revisions. In Dot, try `/men inspect` for the actual route scorers or `/men benchmark` for a simulation. Live optimisation needs two eligible gateways on the same lane. See the [benchmark report](Verification/AtlasZero43.md).

## Relay on Mac

Use **File → New Relay Window** on a [paired Mac](AtlasRelay.md). This window uses an ephemeral WebKit store with a private SSH connection to the Pi for public HTTPS sites. Regular Meridian windows continue using Chromium directly. The single exit sees destination hosts and shares the Pi’s public IP.

## Workspace on Mac

Open **Workspace** in the tab strip or the Mac menu bar. Choose a board, Notebook, a research tool or a browser action. **Saved answers** contains your AI reports and notes. **Notebook** contains your own pages and web clips. **⌘K** searches commands, open tabs and bookmarks. Use ↑ and ↓ to move, Return to open, and Escape to cancel.

- **Corkboard** pins notes, pictures and web clips to a cork surface. Select two items and use **Thread** to connect or disconnect them.
- **Notebook** keeps editable pages, formatting, highlights, bookmarks, search and clipped sources together.
- **Mind Map** creates branching topics. Add children and siblings, rearrange branches or use **Arrange**. Brainstorm accepts one branch per line. On supported Macs you can ask the on-device model for editable suggestions.
- **Clip Webpage** (⇧⌘C) starts with your selection or a short excerpt. You can edit it, capture the visible page, drag to crop, and save to Corkboard, Notebook, Mind Map or Whiteboard. A source link stays with the clip. Fragments and query parameters are omitted by default. Sites with page visibility blocked permit only a link and your own notes.
- **Focus Timer** has an adjustable dial, short and long breaks and an optional chime. The countdown stays in the tab strip across tabs in the same profile.
- **Clipboard History** (⌃⌘V) is off by default. When enabled, it checks for text and image copies while a regular Meridian window for that profile is active. It keeps up to 40 entries and 6 MiB, with search, copy, delete, pause and clear controls. Meridian skips marked concealed and transient items and filters some common secrets. These checks cannot identify every sensitive copy. Pause capture before copying secrets. Clearing saved copies leaves the system clipboard unchanged.
- **Smart History** (⌥⇧⌘H) searches this profile's existing visit titles, URLs and timestamps on this Mac. Try `site:github.com last Thursday`, `yesterday after 3pm` or a quoted phrase.
- **Split Screen** (⌥⌘S) shows two to four websites in one window. Choose existing tabs or enter new addresses. Click a pane to navigate it, drag the dividers to resize or double-click to balance. Selecting another tab parks the split. Returning to a member restores it. Exiting the split leaves the tabs open.

Boards, notebook pages and saved clipboard items live in each regular profile's local encrypted vault. Workspace pages stay out of browsing history, synced tabs and restored website sessions. Opening a tool brings back its saved content. Private windows can split pages and search their own tabs without opening stored Desk content.

### Island and seasonal themes

Hover at the camera or click either side while a regular Meridian window is active. On displays with no camera cutout, use the black control in the tab strip. Switch tabs, open a board, control the profile’s focus timer, check downloads or open Dot. Press Escape or move away to collapse. **Settings → Island** controls visibility, hover delay and live activities. The layout follows the [Atoll reference](https://github.com/Ebullioscopic/Atoll). Meridian implements its own SwiftUI views and non-key AppKit panel. No separate Atoll installation, system media access or global keyboard monitoring is needed.

**Settings → General → Seasonal themes** decorates the tab strip and new tabs for Halloween in October and Christmas in December. Meridian follows your Mac’s local date and keeps your selected light, dark or system appearance.

### Whiteboard on Mac

Open **Workspace → Whiteboard** or press **⌥⌘B**. Start drawing directly. The tray holds six markers and a felt eraser. Pick a colour with **1–6**, use **E** to rub through part of a stroke, and press **⌘Z** to undo a sweep. Click the round ink sample to set the thickness. The wipe button clears ink or all unlocked items.

Hold Space and drag to pan. Pinch to zoom. The four-square menu contains the highlighter, sticky notes, text, shapes, arrows, images and optional grid. Use **V** to select, Shift-click to combine selections, and double-click a label to edit it. Export to PNG or PDF from the share button.

The board title opens the local board library. Each regular profile saves boards and embedded images in its encrypted vault. Reopen Whiteboard to resume the last board. These tabs stay out of history, web sessions and account sync. Private windows do not open the library. Files saved through Export and content copied to the system clipboard leave the vault.

## Features

- On Apple silicon, Meridian uses Metal to prepare animated avatars and decorations at display resolution. Core Animation plays the frames while visible. See the [Mac graphics and tab measurements](Verification/Metal.md).
- Drag tabs along the top or in the sidebar. Double-click empty tab strip space to zoom or restore the window. The address field offers recent searches and history from the current profile.
- Private windows use separate in-memory Chromium storage. Private visits and tabs are excluded from the normal library, and native assistance is disabled there.
- Searchable history and bookmarks, Netscape bookmark import/export, find, zoom, printing, and downloads.
- Streaming replies with automatic reasoning and [tool selection](DotTools.md) on Mac. Ask Dot to create, list or reopen a [Canvas](Dot.md#canvas). Code and long answers can open automatically for editing, suggestions and revision history.
- The website panel can include page text on Send without a separate prompt. On allowed sites, Cloud can use a single snapshot for visual questions. Check the viewfinder or disconnect the page before sending. [Attach or paste an image](Dot.md#page-context-and-images) in Cloud chat for a single message.
- Writing assistance with insertion into the original captured editor selection.
- [Workspace](Assistant.md#workspace-in-atlas-021) brings source review, cited reports, blind model comparisons, a local notebook with checklists, prompt templates and full-text chat search to Mac and iPhone.
- Native Markdown responses with headings, lists, tables and copyable code blocks, plus manual and automatic spelling correction in assistant prompts.
- Bounded research mode: read a page, list links, and navigate, with visible progress, cancellation, and at most eight browser actions. It does not submit forms or make purchases.
- Household username/password accounts through the existing Rust ctOS Home API, with a native account screen and encrypted local sessions.
- Per-tab audio mute, preserved through sleep/wake.
- Automatic Mac browser/profile detection and bookmarks/history import; export files remain a secondary option.
- Manage extensions in a regular Meridian tab. Open Downloads with ⇧⌘J, pause or resume transfers and reveal completed files in Finder. Right-click a webpage image to copy or save it.
- Resource saving for eligible inactive tabs, with automatic timeouts and manual sleep/wake actions. Active media, unfinished input and other ongoing work keep a tab awake.

See [Assistant.md](Assistant.md), [Encryption.md](Encryption.md), and [ChromiumEngine.md](ChromiumEngine.md).

## Accounts

On Mac, click the top-right avatar and choose **Sign in or register**. The account window belongs to the active browser profile. Manage your appearance in **Settings → Profile** and automatic sync in **Settings → Privacy & data**. See [Online accounts](OnlineAccounts.md).

### Optional private Home connection

Open **Settings → Privacy & data → Private Home connection** for the separate household account. Meridian uses the pinned Home API certificate for this connection. Existing paired devices retain their separate credentials.

An administrator creates a private, single-use invitation on the Home Mac; the first invitation creates the first administrator. The account form lets you choose a username and a password of at least 12 characters. Passwords are sent only to the pinned Home API and are never saved by the browser. Access and rotating refresh tokens are stored in the encrypted vault. Website sign-ins, Apple Intelligence, and local browser data remain separate from the household account.

The central API now uses local PostgreSQL for persistent data and Redis for bounded session checks and login quotas. Its existing encrypted records were migrated with table counts and value hashes checked before cutover. The original SQLite files remain preserved. The companion backend handles account setup, invitations and backup verification. Meridian account sync now shares bookmarks, history and remote-tab links through the public service. See [BrowserSync.md](BrowserSync.md).

## Local encryption

Settings includes a profile page with local browser statistics, static or animated profile pictures, and editable profile banners on Mac and iPhone. Pictures and banners sync through the Meridian account with encrypted local/server storage. See [Profiles.md](Profiles.md) for supported formats, storage scope, and account screens.

Bookmarks, history, restored tabs, site visibility, assistant settings, conversations, and opt-in notes use CryptoKit AES-256-GCM authenticated encryption. Each record has a fresh nonce and its record identity/version is authenticated. The random 256-bit key is stored separately in this app's Keychain item; it is not stored in preferences or beside the encrypted records. Directories are restricted to mode 0700 and record files to 0600.

Migration reads existing data, writes an encrypted record, decrypts and verifies the disk copy, then removes the old plaintext source. Missing keys, locked Keychain access, invalid data, and authentication failures preserve existing files and block writes. The app displays an explicit unlock/retry action; it does not reset keys or fall back to plaintext.

This vault covers Meridian-owned library and assistant records. Chromium manages its own profile and encrypted cookies; website caches, downloads, bookmark exports, and operating-system backups are outside this vault. FileVault provides separate disk-wide protection. Each device keeps its own vault key. Browser sync uses authenticated HTTPS and separate server-side AES-GCM encryption; portable encrypted recovery and shared device keys are not implemented.

| Data | Location |
| --- | --- |
| Encrypted library and assistant records | `~/Library/Application Support/NativeAtlas/Encrypted/*.ctvault` |
| Chromium profile | `~/Library/Application Support/NativeChrome/Chromium/` |
| Appearance and general browser preferences | Existing application preferences |
| Vault and Chromium cookie keys | macOS Keychain, separate stable app-owned items |
| Build/runtime cache | `.build/` and `.cef/` |

The legacy bundle identifier and storage paths are deliberately retained so the rename preserves existing preferences, sessions, and cookies. Meridian ignores legacy API keys. Connecting Groq creates a separate encrypted key record for the current profile.

## Signing and verification

Rebuilds automatically reuse the installed signing certificate when available and reject silent identity changes. Fresh installs without a signing identity use ad-hoc signing. Set `CTOS_SIGNING_IDENTITY` to a stable signing certificate for ongoing development. The legacy `ATLAS_SIGNING_IDENTITY` variable is also accepted. Rebuilding an ad-hoc app can cause macOS to request access to its own Keychain items again. The existing Chromium Safe Storage item names remain stable to preserve encrypted cookies.

Unit tests use temporary directories and injected in-memory keys. The signed Chromium smoke app uses generated loopback pages, a disposable profile, and its test-only mock keychain. Production browsing uses real Keychain encryption and Chromium's sandbox. See [verification notes](Verification/README.md) for the integration and performance checks.

## iPhone browser

The [iPhone build script](../iOS/build_ios.sh) generates `iOS/ctOSBrowser.xcodeproj` with the `CTOSBrowser` scheme. It requires iOS 26 or later and uses native WebKit, SwiftUI and the shared assistant and encryption code. Its bundle ID is separate from the existing ctOS Home control app.

The phone app includes a top address bar, pull-to-refresh, native Find, desktop/mobile site controls, normal and private tabs, bookmarks/history, native AI with Markdown, Settings, protected inactive-tab resource saving, and online Meridian account sign-in/registration. The bottom bar provides Back, Forward, New Tab, Bookmarks and Tabs. Ask Meridian sits beside the address field; the profile picture opens the combined profile/browser menu. Its optional private Home connection uses an imported public connection profile. Browsing records are encrypted with a device-only Keychain key. Private browsing uses a separate nonpersistent website store. Bookmarks, history and tab links sync through your Meridian account when enabled. Account pictures and banners sync separately; the top bar shows the actual profile picture. Private browsing, website sign-in cookies, AI chats and device keys stay local.

Build without device signing using `./iOS/build_ios.sh`, or open the project in Xcode to select your iPhone and run it with your development team. See [iOS/README.md](../iOS/README.md) for setup and [Docs/OnlineAccounts.md](OnlineAccounts.md) for public account hosting.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New tab / address | ⌘T / ⌘L |
| Close / reopen tab | ⌘W / ⌘⇧T |
| New window / private window | ⌘N / ⌘⇧N |
| Back / forward / reload | ⌘[ / ⌘] / ⌘R |
| Next / previous tab | ⌘⇧] / ⌘⇧[ |
| Dot / sidebar | ⌘⇧L / ⌘⇧S |
| Find / bookmark | ⌘F / ⌘D |
| History / bookmarks | ⌘Y / ⌘⇧B |
| Print / web inspector | ⌘P / ⌘⌥I |

CEF and Chromium license notices are included in the app. This project has no automatic engine-update service, production notarization, Chrome account sync, or guaranteed extension-store/DRM compatibility.

## Browser profiles

Mac and iPhone browser profiles separate website storage, saved browsing, assistant records, preferences and Meridian account sessions. Personal retains the original browser container. Mac profiles sync automatically on sign-in unless sharing has been disabled. Website cookies and passwords stay on the device. See [Profiles.md](Profiles.md).

Mac includes vertical tabs, a bookmarks bar and profile-scoped cross-window tab search (⌘⇧A). iPhone includes profile switching and current-mode tab search. Meridian account sign-in and registration use the native username/password form. Dedicated Google integration controls have been removed from both interfaces; Google websites and the Google search option remain available through ordinary browsing. Historical Meridian features and remaining capabilities are tracked in [AtlasParity.md](AtlasParity.md).
