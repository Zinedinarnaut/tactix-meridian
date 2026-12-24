# TACTIX Meridian for iPhone

TACTIX Engineering’s iPhone browser appears as **Meridian** on the Home Screen. Its bundle identifier remains `com.ziz.ctos.browser.ios` so an update keeps existing profiles and sign-ins. The separate ctOS Home control app is unchanged. The browser targets iOS 26 or later and was developed with Xcode 27.2.

## Build

```sh
./iOS/build_ios.sh
```

This regenerates `iOS/ctOSBrowser.xcodeproj` and performs an unsigned device build under `/tmp/ctos-browser-ios`. Open the project in Xcode, select scheme `CTOSBrowser`, choose your iPhone and development team, and Run for a signed installation. Provisioning and signing are required for a physical phone.

`python3 iOS/tools/test_core.py` runs isolated portable tests using synthetic data. These are core tests, not WebKit rendering or physical-device UI tests.

## Browser

The main screen keeps the profile/browser menu, address editor and compact Ask Meridian button at the top. The bottom bar contains Back, Forward, New Tab, Bookmarks/history and Tabs, with 44-point touch targets. New Tab stays in the current regular/private space. Editing has Cancel and local suggestions; private browsing excludes saved suggestions. Tabs use transient previews without waking sleeping pages. Native Find includes next/previous controls. Desktop/mobile layout changes protect edits and submitted forms; a fresh-copy action is explicit. Animations respect Reduce Motion.

On webpages, sustained downward scrolling slides the bottom bar away and expands the page. A shorter upward scroll brings the controls back. Small reversals and bottom rubber-band return do not toggle it. The bar returns at the top, for refresh/navigation/errors, and after tab, profile, privacy, sheet or app-state changes. It stays visible on short pages, with a webpage keyboard or VoiceOver. Scroll tracking uses WebKit's existing scroll view without replacing its delegate or adding a gesture recognizer. Only visibility changes reach SwiftUI, and a context-reset token keeps the view and coordinator aligned. Reduce Motion uses an opacity transition.

Pull down at the top of a webpage to refresh using WebKit's native reload and a system refresh control with custom artwork. The control supports short pages and ends when navigation finishes, fails or stops, or the page is hidden/closed. A delayed check cannot reload another tab, profile, privacy space or same-URL document. Actual form edits and submitted POST pages require the explicit address-bar Reload action; iframe/canvas/PDF pages are not rejected merely for being unknown to the resource saver.

The refresh control draws a blue/teal ring that follows pull distance, rotates while loading and fades from its current position when finished. A single haptic marks the pull threshold/commit. UIKit still owns activation and the page's inset settlement. Its layers stop when hidden or inactive; Reduce Motion uses a steady ring and short opacity changes.

App controls share short spring/fade timings: press feedback, address focus, tab counters, tab-card reflow, profile selection, banner changes and import status. The loading line finishes then fades. Ordinary webpage scrolling/loading keeps its native surface stable; explicit tab handoffs use a brief page transition. Private-space/profile changes do not retain outgoing content in a transition. Native sheets and menus keep their system presentation. Import parsing and preview combination run off the main thread.

New tabs and tab switches now have an explicit page handoff, with inactive content no longer accepting input during the transition. Private-space changes remain immediate. A hidden bottom bar also releases the bottom safe-area gap so the webpage fills the screen. The combined profile/browser popover shows the profile's real picture and banner, with its existing page actions below. Ask Meridian has a redesigned welcome/transcript/composer; its native text editor keeps focus through per-character draft updates.

Profile picture → Avatar decorations offers the same searchable 637-design collection as Mac. Still previews are bundled; selected original animations load from the authenticated account service and cache encrypted locally. Original picture bytes stay separate, and the decoration choice syncs with the account. See [../Docs/AvatarDecorations.md](../Docs/AvatarDecorations.md).

For isolated refresh-artwork checks, `python3 iOS/tools/generate_refresh_preview.py` generates a separate Simulator fixture using the production indicator. Its source is outside the browser target and has no account, network or Keychain access.

The top address bar supports URLs and search. The toolbar opens tab switching, bookmarks/history, Settings and the assistant. Normal tabs persist in encrypted storage; private tabs use a separate nonpersistent WebKit store and are never added to saved history or sessions. Closing the last private tab replaces its ephemeral website store.

Settings uses matching menu selectors for theme, search engine and resource-saving timeout. Resource saving is enabled by default after 15 minutes of inactivity, with 5/15/30/60-minute choices. Only eligible inactive normal tabs release their WebKit views. Selected, private, pinned, loading, media/capture, dirty-form, uncertain-frame and unsafe-navigation tabs stay awake. Memory-pressure cleanup uses the same protections. An eligible tab keeps its address and scroll position; temporary WebKit interaction state is held only in RAM. Returning to a sleeping tab restores or reloads it. WebKit controls process allocation, so no fixed amount of freed RAM is promised.

## Ask Meridian

The assistant uses Apple's on-device Foundation Models framework. Availability depends on the iPhone, enabled Apple Intelligence, language/region and downloaded model. To opt in to GPT-OSS 120B, tap the model below the composer or use Settings → Ask Meridian. Connect a personal Groq Free key separately on this device. Cloud page sharing asks for confirmation each time. [Assistant setup and privacy](../Docs/Assistant.md) describes the limits and data sent. Chat supports Markdown, code/table rendering, response copying, normal keyboard spelling correction and explicit page-context consent. Private tabs cannot run page assistance. The first phone UI exposes chat and summaries, rather than the Mac's research-agent controls.

## Online account

Open **Settings → Profile** to sign in or create a Meridian account. The same username/password works on Mac and iPhone over the Internet. The Raspberry Pi hosts Meridian accounts through Tailscale Funnel. Groq requests go directly to Groq. See [../Docs/OnlineAccounts.md](../Docs/OnlineAccounts.md).

The signed app uses `CTOSAccountServiceURL`, populated from the project-local `.private/account-service.json` or the build environment. Account HTTPS uses normal system CA and hostname validation. Sessions use separate origin-scoped encrypted records. A Mac session, owner token or password is never copied to the phone. Account identity, bookmarks, history and remote-tab links are shared when sync is enabled. Account pictures and banners sync separately from the optional browser-library sync; statistics stay local.

## Optional private Home connection

On the Mac, expand **Settings → Profile → Private Home connection**, then choose **Export profile…**. Transfer the resulting JSON file using Files/AirDrop, then open the private Home connection in the phone's Profile page and import it. Sign in with your existing household username/password. The private Home listener keeps its invitation-based registration; public account registration is separate.

The file contains only version1, the private HTTPS address and public certificate fingerprint. It cannot contain owner bearers, passwords or session tokens. The phone rejects public/HTTP/loopback addresses, extra fields and invalid pins. Every API request verifies the exact certificate and hostname; redirects are refused. No Mac credentials or existing sessions are copied onto the phone.

The browser's Documents folder is available in Files for public connection profiles and user files. Keys and encrypted browsing/session records remain in Application Support. Importing a connection profile is an explicit action; merely placing a file in Documents does not trust it or sign in.

## Storage scope

CryptoKit AES-GCM records share the existing core with the Mac build. iOS uses a separate device-only, when-unlocked Keychain key and complete file protection. Normal website storage remains managed by WebKit, and downloaded/exported files are outside the browser's custom vault. Account sync shares bookmarks, history and remote-tab links through authenticated HTTPS with encrypted server storage. Website login cookies and device keys are not synced. No password manager or shared-key recovery flow is implemented.
