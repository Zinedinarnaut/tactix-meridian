# Historical ChatGPT Atlas feature inventory and implementation gaps

Researched 15 November 2026, using official OpenAI Help/release material only for the OpenAI feature baseline. TACTIX Meridian is an independent browser from TACTIX Engineering. It does not use OpenAI’s proprietary browser code, ChatGPT service or account system.

## Source boundary

OpenAI's current [Atlas retirement article](https://help.openai.com/en/articles/20001371-chatgpt-atlas-retirement) says ChatGPT Atlas is retired and no longer receives updates. Directly opening the old release-note URL now redirects to that article. Older official Help content remains available in the search index; the historical inventory below uses that indexed content, not a claim that the original application is still supported or was run in this verification session. The index's relative “updated” labels do not establish current availability.

The original October 2025 design baseline and screenshot measurements remain in [AtlasReference.md](AtlasReference.md). Later features should not be treated as original-launch UI. Current independent-app behavior is documented in [AtlasFeatures.md](AtlasFeatures.md); see the [verification notes](Verification/README.md) for completed checks.

## Historical baseline

The indexed [OpenAI release notes](https://help.openai.com/en/articles/12591856-release-notes) describe the following additions. Dates identify the historical release, not availability today.

| Date | Feature baseline | Independent implementation status at this review |
| --- | --- | --- |
| 21 Oct 2025 | Question/URL home, page sidebar, writing help, browser memories, supervised agent | Native home/sidebar/writing tools and opt-in local notes exist. Apple tools have a narrower action budget; they are not ChatGPT Agent. |
| 18 Nov 2025 | Vertical tabs, multiple-tab selection, recent-tab cycling, Google default search, extensions import, passkeys | Google search, normal tab operations and native Mac vertical tabs are implemented. Final vertical-tab UI acceptance is pending. Extensions/passkeys and tab multi-select need separate engine/UI validation. |
| 18 Dec 2025 | Multiple browser profiles; category-selective import | Native profile creation/editing/selection, separate website containers and scoped encrypted records/settings are implemented on Mac and iPhone. Final profile UI acceptance is pending. Typed bookmarks/history import exists; credentials/extensions are excluded. |
| 21 Jan 2026 | Tab groups; automatic ChatGPT/Google search routing | Named groups and automatic routing are not established by current acceptance evidence. |
| 4 Feb 2026 | Saved prompts, tab renaming, DevTools device emulation | Saved-prompt reuse and renaming are useful small gaps. DevTools capability requires checking the bundled engine. |
| 18 Feb 2026 | Cross-window tab search, deduplication, merge windows, AI organization | Mac tab search spans regular windows in the same browser profile; private search stays in its own window. iPhone search filters the current profile's regular or private grid. Search implementation/fixtures are present; final UI acceptance is pending. Deduplication, window merging and AI organization remain gaps. |
| 10 Mar 2026 | Multiple ChatGPT accounts with separate browser data | Independent Meridian accounts and per-profile isolation are distinct; no ChatGPT integration is intended. |

OpenAI's indexed [browsing settings guide](https://help.openai.com/en/articles/12625059) also covered site search shortcuts, a download destination, bookmark organization, time-range data clearing, extensions, saved passwords/passkeys, address/payment autofill, site permissions, cookie controls, languages, zoom/fonts and certificates. The independent app has saved-site/history lists, explicit import/export, downloads and zoom, but that does not establish the remaining settings or password-management behavior.

The indexed [privacy guide](https://help.openai.com/en/articles/12574142) distinguishes browser memories, account memories and website cookies, with per-site page visibility and incognito controls. This app instead stores opt-in local assistant notes and disables assistant page access in private browsing. It has no OpenAI training/data-control settings because it does not send chats to that service.

The indexed [agent guide](https://help.openai.com/en/articles/12628199) described working within an existing browsing session, a separate logged-out mode and custom instructions, with constraints around sensitive actions and system access. Our local assistant's supported tools and limits must remain visible and independently tested; a matching panel does not reproduce those proprietary workflows.

## Prioritized, implementable work

The following are engineering tasks, not promises that all original features are present.

1. **Complete acceptance of the implemented profile isolation.** The original browser profile retains its existing engine container, vault records and defaults. New profiles use stable UUID engine containers, authenticated encrypted record scopes and separate preferences/accounts. Mac selection opens a separate window; iPhone selection preserves live pages in cached profile contexts. Phone fixtures verify real WebKit regular/private cookie separation, scoped libraries and preferences. Final native UI/window acceptance and the Mac engine check belong in the verification report. Profile deletion is not exposed in this release.
2. **Make permission/data controls concrete.** Expose only capabilities supported by CEF/WebKit, show actual camera/microphone/capture state, and support scoped permission revocation. Add explicit time-range/category clearing only with tests proving the selected scope; retain per-profile boundaries and explain website sign-out effects.
3. **Extend tab organization without hidden destructive actions.** Same-profile cross-window search on Mac and current-grid search on iPhone are implemented, awaiting final UI acceptance. Named groups, rename, multi-select, duplicate preview and merging remain possible app-owned additions. Preserve pinned tabs, private boundaries, live forms and window ownership. AI auto-grouping can be an optional local preview after deterministic groups exist.
4. **Add reusable prompts and bookmark folders.** A native Mac bookmarks bar is implemented, awaiting final UI acceptance. Additional organization fits encrypted app-owned records and native UI. Define whether it syncs before adding a server type. Existing browser sync accepts only bookmarks/history/tab links; do not smuggle unrelated payloads into those kinds.
5. **Improve address workflows.** Add user-editable site search shortcuts and bounded arithmetic parsing, with visible engine routing. Never evaluate pasted JavaScript or silently send sensitive text to a remote assistant.
6. **Treat extensions as an engine feature.** Determine supported CEF APIs, permission prompts, popup/toolbar hosting, profile isolation and installation/update provenance. No Chrome Web Store compatibility claim follows from a Chromium logo or extension-list mockup. iPhone WebKit is a separate capability boundary.
7. **Make updates/default-browser registration explicit.** Use actual platform registration and a signed update mechanism with verification/rollback. A toggle alone cannot make an app the system default or provide an updater.
8. **Keep credential features separately authorized.** The user selected saved sites/history/open-tab sync and excluded website cookies/passwords. Do not add credential import, password/payment vaults, cookie sync or Google Chrome Sync under this parity task. Passkey/OS password integration requires a separate platform design.

## Google integration UI removed

The user subsequently requested removing dedicated Google integration from the interface. Mac and iPhone now expose Meridian username/password registration and sign-in without Google buttons, account-linking controls or Google website shortcuts. Existing accounts, backend registration and linked identities are retained. [GoogleSignIn.md](GoogleSignIn.md) records the earlier optional implementation.

Google remains an ordinary search-engine option. Google websites can be opened in any browser profile, with website sessions separate from the Meridian account. This does not enable Google Chrome Sync or transfer website cookies between devices.
