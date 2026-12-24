# Dot in Meridian for Mac

Ask Dot on the new tab or use **⇧⌘L**, **⇧⌥⌘D**, **Workspace → Dot**, Island or the command palette. A web address still navigates. Switch off Agent mode for a regular search. The website toolbar opens a page-specific conversation with separate context permissions. Click the name in that panel to return to the full Dot conversation. Inserting a Workspace prompt always leaves a draft for review.

Regular windows share one conversation per browser profile. Private windows have no Dot. Closing a Dot tab clears its unsent draft and temporary browser. Regular tabs and archived page chats stay separate.

## MEN routing

Ask “Check MEN status”, “Benchmark MEN” or “Optimise MEN routing” in a regular chat. These requests go directly to Meridian’s local Rust helper. They require no model account, send no prompt to a provider and never change the MEN switch. The routing policy belongs to this Mac. It applies across profiles. See [Mesh Encrypted Network](MEN.md) for pairing and coverage.

- `/men status` shows paired gateways, observations and the current revision. Each lane has a load weight per active stream and a multiplier for packet loss. An arrow shows the previous and new values when a command changes a lane.
- `/men inspect` shows the verified ARM64 scoring program for each of the four lanes.
- `/men benchmark` compares selection time and excess delay on simulated traffic without changing the live policy. It breaks down the delay by lane, counts how many groups of observations led to a change, and reports the time spent tuning and verifying each group. A second replay holds stream counts equal to measure the effect of tuning packet loss.
- `/men optimise` or `/men optimize` resumes tuning and evaluates available evidence. The optimiser needs two eligible paths and enough measured observations to adjust weights. Automatic tuning runs locally when MEN is on.
- `/men reset` restores defaults and pauses automatic tuning for this launch.
- `/men history` lists up to eight verified routing revisions, newest first. The list shows policy changes only and contains no browsing history.
- Type `/men rollback` exactly to restore the previous revision as a new verified policy. During a live session, this also pauses automatic tuning until you resume or restart. Existing connections keep their routes. If no prior revision exists, the current policy stays in place.

## Canvas

In full Dot chat or the website side panel, ask “Open a blank canvas” or “Put that reply in Canvas”. The editor opens on the right. Drag the divider to adjust its width. On narrow windows, closing the editor brings the live page back into view.

Ask “Show my canvases” for a numbered list. Say “Open canvas 2”, “Open my canvas called Trip brief” or “Reopen my last canvas”. Meridian looks up titles and opens documents on this Mac. If several titles match, use the number in the list.

A completed fenced code block, a recognisable raw program, a long answer (1,200 characters or 24 nonempty lines) or a request to use Canvas can open the editor automatically. Multiple blocks stay together in Markdown. Say “no canvas” to skip automatic opening for that reply. Old replies and scheduled results never trigger the editor on launch.

Edit directly, or select a passage and enter an instruction in the editor. Without a selection, an edit applies to the entire draft. Review the scope and number of model requests first. A selection includes up to 300 characters on either side for context. A proposal is tied to a document version. Editing the text while Dot is working invalidates the old proposal.

- **Writing** offers suggestions, length and reading level adjustments, polish and emojis. The formatting bar supports headings, bold, italic, strikethrough, links, lists, tasks, quotes and inline code. Use ⌘B, ⌘I or ⌘K with a selection. Undo and redo work in the editor. Markdown stays editable, with a separate preview.
- **Code** offers review, logging, comments, fixes and language conversion. Use the toolbar to indent, outdent or toggle line comments in supported languages. Generated programs are text. Meridian never executes them.
- **History** retains up to 16 versions, coalesces typing and trims older revisions to fit the history budget. Move between revisions, compare changes, copy, export text or save a PDF.
- **Long edits** can use up to twelve calls for prose. Select a smaller passage when a program or fenced Markdown is too large. No partial result is applied if a call fails.

Meridian saves canvases and their versions in separate encrypted records for this profile. With chat history off, newly created canvases, including blank drafts, stay in memory until discarded or Meridian quits. Choose **Save to library** to keep one. Clearing chat preserves saved canvases. Deleting a canvas from the list removes its revision history too.

## Page context and images

The website side panel connects to the current tab when page visibility allows it. Opening the panel alone sends no page content. **Send** can include page text with your question without another prompt. With **Cloud** selected, the model provider receives that content. Click the site chip’s **×** before sending to exclude the page. Use the site information menu to disable visibility for one site, or turn off **Settings → Browsing → Connect Dot to the current page**.

- **Ask about a visual.** In the side panel, try “What does this chart show?” With Cloud selected and the current page connected, a visual question can select a snapshot of the visible page instead of a text excerpt. Look for **Cloud · snapshot** by the site name. Use the viewfinder to turn the snapshot on or off before sending. Turning off the snapshot leaves text connected. Disconnect the page to exclude both.
- **Share an image.** In the full conversation or the side panel, choose **+ → Attach image…** or paste an image with **⌘V**. Use a still image up to 32 MB. Check the preview and use **×** to remove it before sending. A file or pasted picture replaces the page attachment for that message.
- **Share Dot’s browser.** Open the cloud browser alongside full chat. While Dot has control, choose **+ → Attach browser snapshot** to attach one frame of the selected browser. If you took over, choose **Return control** first. Check the entire frame for sensitive content before sending.

Images require **Cloud** chat. Send image questions separately from research, skills or other tools. Meridian prepares one JPEG for that message and leaves the image out of saved conversations and later requests. Your question and the answer can still be saved, including any details the answer describes. Meridian sends no Mac desktop or live video feed to the model. The cloud browser’s interactive stream to your Mac is separate.

## Chat and tools

Click the clock in Dot’s toolbar to see recent and scheduled work by day. Filter by **This Mac** or **Dot Cloud**, or search your messages. Select a task for its timing, status and latest available result. Older Mac tasks may lack a direct link to their last reply.

Open **Settings → Dot tools** to manage MCP servers, plugins and skills. Choosing **Use** prepares a draft for review. Choose **Sources & tools** on a skill to combine selected tabs, cloud browser excerpts, Notebook pages, files, search results or MCP output. See the [skill guide](DotTools.md) for commands and review steps.

Completed replies support headings, lists, quotes, tables, code and links. Research answers turn valid citation numbers into links. The cards below the answer show the page titles and sites, with cited pages first. Expand the list to see the remaining sources. Meridian draws the site marks locally without requesting favicons or loading pages. Use the controls under an answer to copy it, listen, export a PDF or save a new Notebook page. During generation the preview updates in batches. The complete answer replaces the preview when generation finishes.

## Start a conversation

New profiles choose a name, avatar and colour. Existing profiles keep their appearance, notes and conversations. Click the name to open the gallery of 18 animated looks or import a still image, GIF or APNG up to 1 MB. Personalize Dot under **Settings → Dot**. Manage skills, plugins and servers in **Dot tools**. The browser’s own accent slider is in the profile menu.

The status light and profile show recent activity for this profile, including completed cloud tasks. It becomes inactive after 90 seconds. The animated thinking indicator shows actual work and elapsed time. The three-dot menu opens a new window, opens Dot’s browser, pauses the Mac assistant and offers advanced controls.

Choose **Apple Intelligence** for local answers or **Cloud** for remote models. **Dot Cloud** is a separate connection for the hosted browser, tasks and live receipts. On Mac, Dot chooses how much reasoning to use for each request. Quick chats and voice can use the faster model. Larger writing tasks, code and comparisons use more reasoning. Your saved settings, keys and previous conversations stay in place.

## Memory on Mac

Dot can save short details from new direct chats and voice conversations. Try “I prefer short answers” or “I’m building a recipe app.” A local set of English language rules recognises simple first-person statements after the assistant successfully replies. It skips uncertain statements, common credential patterns and many sensitive topics. The rules can miss details or misinterpret a statement. The **Memory saved** or **Memory updated** notice shows the actual note and offers **Undo**.

- **Save a note** by sending “Remember that I like examples in Swift.” Explicit saves work even when automatic saving is off.
- **Review or change notes** by asking “What do you remember about me?” in chat or opening **Customize Dot → Memory**. Edit a note to make it manual. Automatic saves leave manual notes alone.
- **Forget a note** with “Forget my name” or “Forget about Swift.” Dot only removes a single unambiguous match on the current connection. Use the Memory list to delete one or all notes in this profile. Forgetting a note leaves chat history intact. Clearing chat history leaves saved memories intact.
- **Pause learning** by turning off **Save memories automatically**. This leaves existing notes available. Turning off chat history also suspends learning and excludes automatic notes from new direct requests.

The encrypted profile holds up to 50 saved memories. A direct chat can use up to three matching or recent notes for the selected provider and credential. With Cloud selected, those notes go to the model alongside the question. There is no separate learning request. Dot does not scan old chats on launch. Pages, attachments, search results, skills, scheduled tasks and cloud drafts do not teach it memories. The separate browser page notes setting applies to Apple Intelligence.

## Tools and calls

- Ask for a search, a calculation or two independent perspectives in chat. For a public lookup, ask “What is the latest Swift release?” Dot can run a web search automatically without opening the cloud browser. Search terms go to DuckDuckGo, GitHub or Wikipedia. Less certain terms still get a review step. Add “do not search” to stay out of automatic search. Arithmetic runs locally. A Swarm run uses up to three model requests in addition to tool selection.
- Type **/** for a list of skills or try `/polish` followed by your draft. Open **Settings → Dot tools → Plugins**, **Skills** or **MCP servers** to [import skills and plugin bundles or connect a tool](DotTools.md). An MCP action runs only after you choose **Run once**.
- Connect **Dot Cloud** in Dot’s device list, then choose **Open [name]’s browser** or type “Open example.org” to browse alongside your chat.
- **Call → Start call** opens hands-free voice on the Mac. Grant microphone and speech permissions when asked. Speak and pause to send a turn. Dot reads its response and resumes listening. Mute, interrupt, or hang up at any time. Leaving the call ends it. This feature uses the app’s audio connection and has no phone number.
- **Email** opens a draft addressed to the dedicated [Dot mailbox](../Rust/atlas-dot/mail/README.md) with subject `[Dot]`. Provision and enable the worker first. Send plain text from the registered owner address.
- Right-click an answer to copy, hear or save it to Notebook. Use the clock button to search conversations and manage Mac tasks. The profile lists recent outputs.

## Reactions and read receipts

**Sent** means Meridian accepted your message. **Read** shows when Dot started replying, based on the first nonempty answer or a completed local action. During ordinary chat, Dot can automatically react to a personal moment such as “I passed my exam!” without an extra model request. To opt out, add “No emoji reactions” under **Settings → Dot → Replies → Custom instructions**.

The cloud checkmark confirms that Dot Cloud received the read receipt. In the device list, open **Dot Cloud → … → Live receipts** to turn the relay on or off. Its authenticated WebSocket sends a message ID and event type, including emoji reactions and whether a shared task result was viewed. The relay receives no chat text and keeps no offline queue. Turning off chat history also suppresses outgoing chat receipts. Local read status still works when the relay is off.

## Browse with Dot Cloud

**Customize Dot → Allow network access** controls visits to public websites from this profile’s cloud browser. It starts on for connected profiles. Turning it off stops new visits and asks Dot Cloud to close open and hidden desktops. Meridian warns if it can't confirm closure. This switch leaves scheduled tasks, chat and other tools available.

Drag the outside divider to resize the browser. Double-click to reset its width.

**Pink means Dot has control.** Request a public HTTPS page or explicitly ask to search in the cloud browser to open a Chromium tab. Try “go onto YouTube”, “take me to rust-lang.org”, “search GitHub for SwiftUI” or “look up trail maps on nps.gov”. Known names have shortcuts. For an unfamiliar name, Dot searches using the engine selected in Meridian. Supply a domain or URL to go straight there. Site searches use a built-in search page where available and a site-specific web search otherwise. Navigation comes from your request. Dot does not follow instructions found in pages or fill forms for you. To ask about a frame, [attach a browser snapshot](#page-context-and-images).

**Blue means you have control.** Click or scroll inside Chromium, or choose **Take over**. You can use the browser’s own address bar, tabs, menus and interactive pages. While you have control, chat navigation is declined. **Return control** lets Dot respond to a new request. Rejected requests won't run later.

For “search for it” or “look that up”, Dot can search the last eligible user question from the live conversation directly. If there’s no suitable question, it asks for public terms. Asking explicitly to use the cloud browser keeps the browser workflow.

Dot Cloud streams the Chromium window to your Mac. Addresses, searches, clicks, typing and text you paste into that window travel to the cloud browser. Sites see the host’s connection. Use a trusted host and keep sensitive activity in regular Meridian. The remote browser uses a temporary workspace separate from your Mac files, regular tabs, cookies and logins. It supports public HTTPS sites with JavaScript. Local network destinations, browser sync, file transfers, camera and microphone access are disabled. The stream doesn't carry audio.

Dot Cloud hosts up to four temporary desktops at once. Each outer research tab has a separate profile. Inner Chromium tabs share that desktop’s profile. Hiding the panel stops the stream. After ten minutes without navigation or input the profile expires, even if the network drops. Close an outer tab or choose **End browser session** for immediate cleanup. **Start new session** creates a fresh desktop after expiry.

## Schedule in conversation

Send “Remind me in 15 minutes to check the build” or “Summarize GitHub changes in swiftlang/swift every morning at 8 am”. Start with a plain chat message. The selected model interprets the request with your local clock and any scheduling clarifications. Common reminder times also work without a model. Dot can ask for missing details. Review the task, first run, repeat interval and any public keywords in the conversation. Reply with a correction, say **yes** or **cancel**, or click **Schedule**. A suggestion alone never starts a task.

**Mac.** A Mac schedule can run a reminder, a writing task or a public search. Jobs run one at a time while Meridian is running and the profile is unlocked. On return, Meridian catches up once per missed job. If the original provider or Cloud key changes, Meridian pauses the affected model job. The three-minute time limit applies to each Mac model run. Use the clock to review, pause or remove Mac tasks.

**Dot Cloud.** Connect in Dot’s device list. Supported tasks default to Dot Cloud. Choose **This Mac** in chat to keep a schedule local. Dot Cloud supports reminders, GitHub checks and English Wikipedia lookups. A GitHub query like `swiftlang/swift` checks recent commits. Other phrases search for matching repositories. Only public keywords go to the source. If the host has a separate model key, you can enable summaries of public results.

Dot Cloud keeps working when Meridian is closed. Results appear in Dot when it reconnects. **Use in draft** lets you review a result before asking a follow-up. The scheduler receives the tasks you create there. Your Mac’s chat archive, model key, memories, regular browser sessions and notebook stay separate. Reminders appear inside Meridian without SMS, email or push notifications. Cloud jobs repeat by elapsed time, so local time may shift with daylight saving. To stop them, pause or remove them under **Dot Cloud → Tasks**. Disconnecting, signing out or pausing Dot on the Mac leaves cloud jobs running.

## Storage and controls

The encrypted profile retains up to 80 local turns when chat history is enabled. Clearing chat history also clears Dot's local conversation. Saved memories (up to 50) and Mac schedules (up to 32) are kept separately. Forget memories in Customize Dot → Memory and remove schedules in Activity. The [Dot Cloud service](../Rust/atlas-dot/README.md) keeps up to 24 jobs and the latest 48 results for each enabled account. Removing a cloud task also deletes its results from Dot Cloud.

A connected MCP server may have permission to change data. Check its address and arguments before approving a call. Dot cannot run a skill script or schedule unattended MCP calls. Review source links and generated summaries before relying on them.

## Local Rust backend

The [Meridian client core](../Rust/atlas-core/README.md) handles local scheduling decisions, saved-note ranking, request routing, prompt budgets, cloud response decoding and atomic commits of encrypted chat on Mac. Cloud decoding runs off the UI thread. Meridian checks for cancellation before showing each update. Meridian keeps the existing profile format and saves completed turns on a background queue. If you see an unsaved warning, retry or copy the latest replies before quitting. Clearing chat also cancels pending saves.

## Verification

Run `./script/atlas_swift.sh test --filter Dot` for synthetic local profile, model, scheduling, cloud transport and viewport checks. Set `ATLAS_DOT_PREVIEW` to an existing private directory to include AppKit layout renders. Run `cargo test --manifest-path Rust/atlas-dot/Cargo.toml --locked` for service tests. See [Raspberry Pi browser setup and verification](../Rust/atlas-dot/browser/README.md) for live Chromium checks.
