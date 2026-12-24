> This is historical design research for TACTIX Meridian. References to ChatGPT Atlas describe the original OpenAI browser. The app does not bundle these reference images.

# ChatGPT Atlas reference and implementation boundary

Researched 15 November 2026 (Australia/Sydney). The visual target is the **original October 2025 macOS Atlas**, rather than the later vertical-tabs redesign. This repository is an independent native recreation; OpenAI did not publish the application source or OWL binaries.

## Primary references

- [OpenAI launch announcement, 21 October 2025](https://openai.com/index/introducing-chatgpt-atlas/)
- [OpenAI engineering article, 30 October 2025](https://openai.com/index/building-chatgpt-atlas/)
- [Atlas release notes](https://help.openai.com/en/articles/12591856-chatgpt-atlas-release-notes)
- [OpenAI logo source and attribution](https://openai.com/brand/); [official asset archive](https://cdn.openai.com/brand/OpenAI-Logos-2025.zip). The ChatGPT/OpenAI mark belongs to OpenAI and identifies the service, not this independent app.

## Original experience

The launch combined a question-or-URL new tab, ordinary browsing, a contextual assistant beside the page, inline writing help, optional browser memories, history-informed suggestions, and a supervised agent. Site visibility and incognito controlled access to page context. Imported bookmarks, history, and passwords eased onboarding. Agent operation used the current browser session, with an optional fresh logged-out session. Paid-plan access, ChatGPT account memory, and proprietary service behavior cannot be reproduced by a native shell alone.

Later additions should not be mistaken for launch UI: vertical tabs arrived 18 November 2025, tab groups in January 2026, and tab auto-organization in February 2026.

## Public technology and workflow

The engineering article describes SwiftUI and AppKit UI, Metal effects, and Chromium. Its proprietary OWL layer moves the Chromium browser process into a host service and connects it through Mojo, with custom Swift/TypeScript bindings. Host surfaces are composited into an NSView through CALayerHost. Profiles, sessions, web contents, input forwarding, and engine services are abstracted behind a Swift API. Prebuilt engine artifacts let most UI engineers iterate without rebuilding Chromium; small upstream patches ease engine updates.

A public Chromium integration can reproduce the engine family and native UI approach. It must not be described as OWL or as identical source/process isolation without evidence.

## Visually inspected official screenshots

Local reference images are research material, never rendered as the app UI.

| File | Source | Evidence |
| --- | --- | --- |
| `References/Suggestions.png` | [Original launch asset](https://images.ctfassets.net/kftzwdyauwt9/axYUBJJCjU0qUf2hUWXpF/8764219debcf3479ad305a54a5870a6e/Suggestions.png) | Normal home; white content, centered mark, slim composer, four suggestion rows |
| `References/Sidechat.png` | [Original launch asset](https://images.ctfassets.net/kftzwdyauwt9/6SMGK5MRnAnul7r1taK5lj/b615822611883272d4a3c2957f718000/Sidechat__2_.png) | Browsing and contextual assistant |
| `References/AtlasBlog_Hero.png` | [Engineering article hero](https://images.ctfassets.net/kftzwdyauwt9/1ZfyDtGIW848OfrnJTaS9Z/6285496b60a6156fad19eddd9801bf87/AtlasBlog_Hero.png) | Agent-selected expanded composer and glow |

### Measured proportions

Measurements use the 2048 x 1152 reference export and describe the screenshot, not guaranteed Apple-point values.

- Normal reference browser frame: 1494 x 999, at x277/y77. Tabs occupy 48px and navigation occupies 49px. Traffic lights sit left; active tabs have rounded upper corners and meet the white toolbar. Profile avatar is far right.
- New-tab navigation shows sidebar, back, forward, and reload at left. The omnibox is visually absent at rest. The upper-left content model selector is approximately 20px.
- Normal home: subdued central mark, 56px; composer x595/y523, 858 x 62 with 31px radius, light gray border and subtle shadow. Plus at left, placeholder in gray, microphone at right. Four flat suggestion rows below at approximately 49px spacing, each with one small emoji and black title followed by gray detail.
- The normal content background is white. Blue/purple promotional backgrounds outside the window are not in-app wallpaper. The engineering hero glow belongs to an agent-selected interaction state; its black floating caption is a demo cursor annotation.
- Sidechat uses the same browser frame and a 411px right pane, about 27.5% width, with a fine divider and near-white background. A pale-blue Ask ChatGPT pill sits at the right of the navigation row. The idle address is centered and unoutlined.
- Sidebar top controls are collapse-left and compact menu-right. Prompts and attached-page chips align right in pale-blue capsules; assistant content is plain 15px text with modest hierarchy. A bottom composer reserves about 110px, with page-context chip, plus, input, mic, and black send/stop circle.

## Asset

`Sources/Atlas/Resources/ChatGPTMark.png` is the unmodified black monoblossom PNG from the official archive (721 x 721, transparent). Render it as a monochrome template for the home/service affordance. Do not make it this independent app’s icon or imply affiliation.

## Research verification

Official pages were fetched through web tools. Official PNGs were downloaded from the launch/engineering CDN and viewed directly. The in-app browser encountered a server/challenge page on openai.com; no challenge was bypassed. `References/AtlasSidebar.jpg` is a secondary-source screenshot of the original left conversation navigation from [01net](https://www.01net.it/come-iniziare-ad-usare-su-mac-chatgpt-atlas-il-browser-che-cambia-il-modo-di-navigare/); the official Sidechat image is the primary assistant-pane reference.
