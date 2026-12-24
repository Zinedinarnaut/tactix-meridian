# TACTIX Meridian features

TACTIX Engineering’s Meridian browser keeps the bundle identifiers, storage paths and Keychain items from earlier releases. Existing users keep their saved data and website sessions. The ctOS Home control app and its private API remain separate products.

The Mac app uses SwiftUI and AppKit around Chromium through the public Chromium Embedded Framework (CEF). The iPhone app uses SwiftUI and native WebKit. Mac browsing requires macOS 14 or later; the iPhone target requires iOS 26. Apple Intelligence additionally requires a supported device, enabled system settings and an available on-device model. See [Assistant.md](Assistant.md) for assistant behavior and [verification notes](Verification/README.md) for actual build, smoke and device acceptance results.

## Mac browsing

| Feature | How it works |
| --- | --- |
| Tabs and windows | Drag a tab across its group or up and down in vertical tabs. Pinned tabs stay together. Double-click empty space in the tab strip to zoom or restore the window. Private tabs use separate in-memory storage. |
| Address and search | Click the address field or press **⌘L**. Recent searches and visited pages come from this profile’s history. Use the arrow keys and Return to choose a row, or Escape to dismiss. Private windows omit suggestions. |
| Saved sites and history | Bookmark a page with **⌘D**; search the library sidebar. Bookmarks can also be exported as HTML. |
| Find on page | **⌘F** opens Chromium's page search with next/previous results. |
| Zoom | **⌘+**, **⌘−** and **⌘0** change or reset the current page's zoom. |
| Print and PDF | **⌘P** opens the printing flow. Use its PDF destination to save a page as PDF; there is no separate background PDF-export command. |
| Downloads | **⇧⌘J** opens active and recent transfers. Pause, resume or cancel a transfer, see progress and speed, and reveal completed files in Finder. Clearing the list leaves files on disk. |
| Images | Right-click an image and choose **Copy Image**, **Copy Image Address** or **Save Image As…**. |
| Hardware acceleration | **Settings → General → Performance** controls graphics acceleration for the whole app. Quit and reopen Meridian after changing this setting. |
| Developer tools | **⌘⌥I** opens Chromium's web inspector. |
| Tab mute | A tab's context menu offers **Mute tab** or **Unmute tab**. A muted tab has a clickable speaker indicator. This controls that browser tab's playback, including after sleep/wake. |
| Memory saver | Eligible inactive tabs release their Chromium browser after 15 minutes by default. Settings offers 5/15/30/60 minutes and an off switch; tab menus offer manual sleep/wake. |

Memory saver protects selected, pinned, private or loading tabs, active media/WebAudio, capture, downloads, unfinished input, active editors and assistant work. Unknown page state stays awake. Chromium must acknowledge a non-forced close before a tab is marked asleep; a denied unload keeps its existing browser. Waking retains the tab's identity, address, title, pin, zoom and mute setting, and reloads the page with a fresh back/forward stack. No particular amount of freed RAM is promised.

Private visits and tabs stay out of normal history, restored sessions and account sync. Page assistance is disabled in private browsing. The Mac's website context menu offers native spelling suggestions and explicit **Fix spelling**, **Improve writing** and **Ask Dot about selection** actions. Sensitive fields and stale editor replacements are guarded. Automatic spelling correction applies to the native assistant prompts; it is not a promised automatic correction mode for website fields.

## iPhone browsing

The address/search field sits at the top, with suggestions while editing. The bottom controls provide navigation, **Dot**, the tab switcher and the browser menu. Normal and private tabs, bookmarks/history, page sharing, pinning and protected inactive-tab cleanup use the phone's WebKit implementation.

Choose **Find on page** in the browser menu, or the matching address suggestion, to open WebKit's native find interface. **Request desktop site** and **Request mobile site** change a tab's preferred presentation. A page reload is allowed only for a known clean GET page; a page with possible edits or submitted form data instead offers to open a new copy while keeping the original intact. The website still decides which layout it serves.

## Import from another browser

On Mac, open **Settings → Import**, or **Profile menu → More tools → Import browser data…**. Meridian detects browser data on this Mac. Choose a browser, choose its profile if it has several, select Bookmarks and/or History, and press **Start import**. No export file is needed. The source browser remains unchanged, and the import adds to this Meridian profile’s encrypted library without replacing existing items.

Detection supports Chrome-family profiles, Safari and Firefox. SQLite history is read through a read-only live-WAL snapshot. A protected Safari folder may require macOS Full Disk Access; permission failures are shown without bypassing the OS. Named Safari profiles expose history only; Default is the route for shared Safari bookmarks. Passwords, cookies and website sign-ins are not imported.

On iPhone, imported bookmarks/history arrive through the same Meridian account when sync is enabled on both devices. iOS does not expose other browsers’ private storage. **Import an export file** remains available for files from another computer; expand ZIP archives in Finder or Files first.

### Export files (secondary option)

| Export | Accepted data |
| --- | --- |
| Safari | Netscape bookmark HTML and Safari history JSON with history schema version 1. Safari's browsing-data export can contain both in a ZIP. See [Apple's export guide](https://support.apple.com/guide/safari/export-browsing-data-ibrwebf10132/mac) and [documented Safari export schema](https://developer.apple.com/documentation/safariservices/importing-data-exported-from-safari). |
| Chrome | Bookmark HTML from Bookmark Manager; history JSON from Chrome/Google Takeout containing `Browser History` visits. See [Chrome bookmark export](https://support.google.com/chrome/answer/96816), [Chrome data export](https://support.google.com/chrome/answer/10248834) and [Google's schema](https://developers.google.com/data-portability/schema-reference/chrome). |
| Edge | Favorites HTML from **Favorites → More options → Export favorites**. See [Microsoft's guide](https://www.microsoft.com/en-us/edge/learning-center/how-to-organize-sync-bookmarks-across-browsers). |
| Brave | Bookmark HTML from the Bookmark Manager's export action. See [Brave's guide](https://support.brave.app/hc/en-us/articles/360019782291-How-do-I-import-or-export-browsing-data). |
| Firefox | Exported bookmark HTML. Firefox JSON/JSONLZ4 restore backups are not accepted as bookmark exports. See [Mozilla's guide](https://support.mozilla.org/en-US/kb/export-firefox-bookmarks-to-backup-or-transfer). |
| History CSV | A URL column plus an explicit visit timestamp: ISO 8601, named Unix seconds/milliseconds/microseconds, or Chromium's exact `last_visit_time` column. Quoted fields and Unicode are supported; ambiguous numeric dates are refused. |

Review the category counts and skipped entries, choose bookmarks/history, then explicitly import. Existing records remain, duplicate bookmarks are skipped by normalized URL, and duplicate history visits by URL plus visit time. Different visits to the same address can remain. Folders flatten into saved sites. Imported history fills available space without evicting existing history.

File-based import reads only selected exports. Browser discovery reads app/profile metadata, and automatic import reads bookmark/history files only after Start import. Neither route fetches bookmark URLs or changes source files. Passwords, cookies and payment data are outside this import flow; password/payment CSVs are rejected. Files are bounded to 32 MB each and 100,000 entries per parsed export. Imported saved sites/history join account sync when it is enabled.

## Mac extensions

Open **Profile menu → Extensions** in a normal window. Meridian opens or selects an Extensions tab for that profile. Use it to view permissions, enable or disable extensions and remove them. For a trusted local extension, enable **Developer mode**, choose **Load unpacked** and select its manifest folder. Meridian keeps its management tab out of website history, saved sessions and sync.

The management entry is disabled in private windows. A generated Manifest V3 fixture verifies actual installation, content-script execution, default private exclusion, normal-profile isolation, disable/enable and removal. Chrome Web Store installs and arbitrary third-party extensions are not certified by that fixture.

## Account sync and storage

On Mac, select the avatar, then **Sign in or register** to open the dedicated account window. Sign into the same Meridian account on your devices. Use **Settings → Privacy & data → Browsing data** to control automatic sync. Meridian shares saved sites, history and normal tab links. Opening an entry under **Tabs from other devices** creates a new local tab.

Each device retains up to **3,000 local history entries**. Automatic retention eviction is not a request to delete history everywhere. Deliberate bookmark/history removal or a clear action sends deletion intent for the affected records. Browsing sync excludes cookies, website passwords, private tabs, assistant chats/notes, local statistics and encryption keys. Account pictures, banners and decoration choices sync separately. Turning sync off stops exchanges; it does not erase the already stored server copy. Offline changes remain local until a later successful exchange. See [BrowserSync.md](BrowserSync.md) for the protocol, deletion and recovery details.

Device records use the app's authenticated AES-256-GCM vault with a separately stored Keychain key. The server encrypts browser payloads and device names at rest using AES-GCM and a separate server key. Record/account/device identifiers, revisions, timestamps, sizes and deletion metadata remain available to the service. The server can decrypt synchronized content: this is **server-side encryption, not end-to-end encryption**. Website caches, downloaded files and exported files remain outside the custom vault. See [Encryption.md](Encryption.md).

Online account and sync traffic use the configured public HTTPS service. Its current Cloudflare Quick Tunnel address is temporary: the Mac, service and tunnel must keep running, and restarting the tunnel can change its hostname. A stable public address needs an owned domain and named tunnel. The native apps embed the configured origin before signing; a changed origin requires updated builds and a new sign-in. See [OnlineAccounts.md](OnlineAccounts.md).

The public browser service does not expose the private Router, MM2, Roblox, Watch or owner-pairing routes. The optional pinned **Private Home connection** keeps its own credentials and behavior. This browser release does not turn Meridian into the ctOS Home control app or alter those clients' permissions.

Chromium on Mac does not imply Google Chrome account services, extension-store compatibility or guaranteed protected-media playback. The iPhone browser uses WebKit throughout.
