# Dot on Mac and Ask Meridian on iPhone

## Mac assistant controls

On Mac, ask [Dot](Dot.md) on the new tab or open the website side panel. Dot chooses how much reasoning to use and [which tools to offer](DotTools.md#ask-in-ordinary-language). The page panel and full conversation have separate histories. Click the name at the top of the panel to return to full chat.

- **Page context.** Opening the panel connects to an allowed page without sending it. When you send a question, the connected page can supply text without a separate sharing prompt. For visual questions, Cloud can receive a single snapshot instead. Disconnect the site chip before sending to exclude the page. Use **Settings → Browsing → Connect Dot to the current page** for the default and site information for individual websites.
- **Images.** Choose Cloud in **Settings → Dot → Connection**. In full chat or the side panel, use **+ → Attach image…** or paste with **⌘V**. Remove an attachment with **×**. On a connected page, visual questions can turn on the viewfinder automatically. Turn it off for text only. To share a single frame of Dot’s own browser, use **+ → Attach browser snapshot** in full chat while Dot has control. See [page context and images](Dot.md#page-context-and-images).
- **Canvas.** Code and long answers can open in an editor alongside chat. Ask “Put that reply in Canvas”, “Open a blank canvas” or “Show my canvases”. [Canvas](Dot.md#canvas) supports editing, suggestions and version history. Launch and reopen it through conversation.
- **Replies.** Under **Settings → Dot → Replies**, choose a style and length, then add optional instructions. Dot can react automatically to clear personal moments during ordinary chat. Add “No emoji reactions” to **Custom instructions** to opt out. [Live receipts](Dot.md#reactions-and-read-receipts) are a separate Dot Cloud setting.

Meridian encrypts reply preferences separately for each model provider. Cloud receives the preferences you choose for Cloud chat. The speaker button reads completed replies aloud on the Mac. **Actions** on a webpage includes summaries, checklists, figures and claim review.

The usage meter under **Settings → Dot** shows a local 24-hour token estimate and available [provider limits](https://console.groq.com/docs/rate-limits). That estimate covers measured GPT-OSS use with the current profile and key. Other devices, models, missing reports and shared organization usage can affect the actual balance. Meridian does not make background requests to check usage.

## Workspace in Atlas 0.21

The following Workspace walkthrough covers the original Atlas 0.21 interface. In current Mac builds, use Dot for automatic research and open Workspace to revisit saved answers, prompts and chats. On iPhone, open **Ask Meridian** and tap the four squares beside chat history. Workspace requires a regular, unlocked profile.

On Mac, close Workspace with the **×** in its header. In the browser, **⌘W** closes the selected tab, **⇧⌘T** reopens it and **⇧⌘W** closes the window.

### Research

1. Choose a sample question or enter your own. **General** searches DuckDuckGo and English Wikipedia. **Code** searches GitHub and DuckDuckGo. **All** searches all three. You can also choose one service.
2. The selected search services receive the question by default. Choose **Use separate search keywords** to send only public search terms to them. For a single project, choose **GitHub** and use the owner and repository name separated by a slash. The Odysseus example fills both fields for you.
3. Click **Find sources** to run the selected searches in parallel. Review the results. The first five distinct results are checked by default. Clear checkboxes to leave out sources, then select any replacements. A partial search can still return usable results.
4. **Write report** uses your current model. With Apple Intelligence, synthesis happens on the device. With GPT-OSS, one Groq request contains the question and bounded excerpts from the selected sources. Neither option includes your open page, chat history, browser memories or notebook. No search runs until you choose **Find sources**.
5. Follow a numbered citation or click a source to open a Meridian tab. Expand **Excerpts used for this report** to inspect the text supplied to the model. Check claims against their sources before relying on them. Save to **Saved answers** on Mac or **Notebook** on iPhone, copy Markdown or export a Markdown file.

Meridian uses general web snippets. For selected Wikipedia and GitHub results it can request longer excerpts from the [MediaWiki extracts API](https://www.mediawiki.org/wiki/Extension:TextExtracts#API) and [GitHub README API](https://docs.github.com/en/rest/repos/contents#get-a-repository-readme). If a longer excerpt is unavailable, the original snippet stays available. Meridian ranks README passages locally. No arbitrary result page is fetched automatically. Only the report, source titles and links are kept when you save. The search and evidence text is temporary.

### Compare

Select a connected GPT-OSS model in **Assistant models** and enable Apple Intelligence on the device. **Compare** sends the same standalone question to each model in parallel, making one Groq request. Meridian randomly assigns the A and B labels. Read both answers, then pick **Prefer A**, **Tie**, **Prefer B** or **Reveal models**. On iPhone switch between A and B above the answer. If only one model responds, you can keep that answer without voting. **Combine** asks Apple Intelligence to reconcile the two drafts on the device. A saved comparison includes the identities, your vote if you chose one, the completed answers and any combined answer.

### Saved answers, Prompts and Chats

On Mac, the assistant library is called **Saved answers** and the separate **Notebook** tool holds your personal pages. On iPhone the assistant library retains the **Notebook** label. Use the note button beneath an Ask Meridian response to start a note with the answer and its source links. Use **New note** for a blank Markdown document. Add comma-separated tags, pin entries, and search by title, body, tag or source. **Add a task** appends a Markdown checkbox. In Preview, tap the checkbox to change its state, then **Save**. If another window changed the same entry, you can save a separate copy.

Use a starter under **Prompts**, customize it with the pencil, or create your own. Inserting a prompt appends it to the editable Ask Meridian draft. You decide when to send. **Chats** searches saved conversation titles and message bodies for the active profile. Opening a result resumes that chat. The Mac library sidebar also searches message text.

Notebook and custom prompts use a separate authenticated encrypted record per profile on each device. They stay local and are independent of chat history and account sync. Clearing chats preserves deliberately saved notes. Exported Markdown and copied text leave the vault. **Stop** cancels ongoing work. Closing Workspace asks before discarding completed unsaved results.

The workflow draws on the [Odysseus research design](https://github.com/odysseus-dev/odysseus/blob/dev/specs/research.md), [blind comparisons](https://github.com/odysseus-dev/odysseus/blob/dev/specs/compare.md), [notes](https://github.com/odysseus-dev/odysseus/blob/dev/website/notes.md) and [presets](https://github.com/odysseus-dev/odysseus/blob/dev/src/preset_manager.py). Meridian implements the workflows independently in Swift using its existing model clients, Markdown renderer and profile storage. No Odysseus service, assets or source files are bundled. See the [verification notes and layout previews](Verification/AtlasWorkspace.md).

## Connect a cloud model

**Cloud** in the Mac model selector uses your personal Groq API key. **Dot Cloud** in the device list is the [separate service](Dot.md#browse-with-dot-cloud) for the hosted browser, scheduled tasks and live receipts. Connecting one does not configure the other.

1. Create a personal key in [Groq Console](https://console.groq.com/keys). Check the organization’s billing plan first. Separate keys make individual devices easier to revoke.
2. On Mac, choose **Meridian → Settings → Dot → Connection → Connect…**. On iPhone, open **Settings → Ask Meridian** or tap the model name below the composer.
3. Paste the key only in the **API key** field and choose **Connect**. Meridian checks model access without sending a chat and encrypts the key for this profile. The Mac selector displays **Cloud**, and the iPhone selector displays **GPT-OSS 120B**.
4. Switch back to **Apple Intelligence** using the model selector. **Remove…** on the Mac or **Remove key…** on iPhone deletes the local copy. Revoke the key at Groq to invalidate copies in other devices or backups.

The key and selection are local to this device and browser profile. Set up each separately. The Meridian account server, sync system and Chromium helpers do not receive the key. Meridian never creates a subscription or adds billing. **Groq determines pricing from the organization that owns the key.** The model catalog does not confirm the account’s plan. A paid key can incur charges.

## Thinking and tools

On Mac, ask in ordinary language. Try “Look up the README for swiftlang/swift on GitHub and give me two independent perspectives.” Dot chooses the tool and reasoning effort. The timer reflects work in progress. Model reasoning stays separate from the visible response.

On iPhone, select GPT-OSS in Ask Meridian. **Fast**, **Think** and **Deep** adjust [reasoning effort](https://console.groq.com/docs/reasoning). **Tools** and **Swarm** apply to one message. Enter public keywords separately to limit what reaches a search service. If the keyword field is empty, the question can become the query.

| Choice | What happens |
| --- | --- |
| Web search | Meridian requests the [non-JavaScript DuckDuckGo results page](https://duckduckgo.com/duckduckgo-help-pages/features/non-javascript) and passes up to five organic titles, hosts and snippets to the selected model. |
| GitHub | Use search terms such as `web search language:Python stars:>100` to [find public repositories](https://docs.github.com/en/rest/search/search#search-repositories). Use an exact `owner/repo` such as `swiftlang/swift` for a [public README excerpt](https://docs.github.com/en/rest/repos/contents#get-a-repository-readme). No GitHub sign-in is needed. |
| Wikipedia | Meridian requests up to five English Wikipedia search results and provides excerpts to the selected model. |
| Calculator | Enter arithmetic such as `(48 + 12) × 15%` to get `9`. The decimal calculator runs locally without calling a model or search provider. A percent means divide by 100. |
| Swarm | Two independent GPT-OSS calls examine the question in parallel. The analyst proposes findings, the reviewer checks assumptions and gaps, and the third call reconciles their briefs. The specialists use low effort, and the final answer uses the turn’s reasoning level. Swarm alone makes no request to a search provider. |

A search can be combined with Swarm. Follow a numbered reference or expand the sources below an answer to see the original links. Search snippets and README excerpts can omit important details. Check the original before relying on a claim.

## What leaves the device

Apple Intelligence is the default. Existing installations keep local inference until a user connects Groq. Private browsing disables the assistant. No failed request is automatically retried against another provider.

With Cloud selected, Meridian sends your prompt and relevant reply preferences directly to Groq over HTTPS. An ordinary follow-up can include the previous exchange from the same live session. Full Dot chat can include relevant memories that you saved for this model and credential. Reopening an archive does not automatically send its contents. When you select files, notes or tool output in a [skill](DotTools.md), review the excerpts before you send them.

On **Mac**, a connected page can supply text on Send without an extra confirmation. A visual question on an allowed page can instead supply a single JPEG of the visible webpage. The site chip shows **Cloud · snapshot** for this mode. Check visible personal details before sending. Files, pasted images and manually attached cloud browser snapshots also use one JPEG for one message. The model gets no live video feed or desktop access. Meridian excludes the image bytes from saved conversations and follow-ups. The question and answer can remain in history. Image requests require Cloud chat and run separately from research.

On **iPhone**, use **Attach excerpt once** or a page question and review the site in the confirmation. Both devices enforce site visibility. Text you paste or reuse as a draft leaves the device when you submit it to Cloud. You can manage [provider data controls](https://console.groq.com/docs/your-data) separately.

Search runs independently from the model. Meridian sends the query once to the selected provider over an ephemeral HTTPS connection. Meridian passes the question and bounded excerpts of results to the selected model. It excludes attached page text, prior chats, selections and notes from research requests. A search provider sees the query and network address. Use separate public keywords to avoid sending your entire question to that provider. No automatic fallback sends a failed query to another service. Meridian never runs instructions found in a result as browser actions.

Swarm sends the same question and any search evidence to both specialists. Their short drafts go to the final answer call and stay out of saved chats. When conversation saving is on, the local encrypted record includes the displayed messages, tool attribution, source titles and destination links. A subsequent ordinary Groq chat can include the previous visible text exchange. No tool or query is automatically repeated.

### Usage and errors

The app uses the [Groq chat API](https://console.groq.com/docs/api-reference). The main text model is `openai/gpt-oss-120b`. Quick Mac conversations and image requests can use `qwen/qwen3.8-27b`. If the quick model rejects a text request before streaming begins, Meridian can switch to the main model. Image requests cannot use this fallback. Ordinary messages have up to 5,000 UTF-8 input bytes including excerpts and follow-ups. Low, medium and high reasoning effort allow up to 1,536, 2,048 and 3,072 completion tokens respectively. More reasoning leaves less room for input. Research uses separate budgets for question, evidence and replies. Swarm accepts a short question up to 420 UTF-8 bytes, and each set of search terms can contain up to 256 bytes.

One Swarm turn uses up to three model requests. Frequent or concurrent requests can exceed the [organization’s limits](https://console.groq.com/docs/rate-limits). Stop cancels the active search and model tasks, although a provider may already have processed some work. If search returns no usable evidence, Meridian reports the issue and skips inference. Providers may enforce limits, change markup or require an interactive browser check. Search in a regular tab or try another tool in that case.

### Implementation references

The Swift implementation separates search from inference, following patterns in [Open WebUI’s search provider](https://github.com/open-webui/open-webui/blob/main/backend/open_webui/retrieval/web/searxng.py) and [GPT Researcher’s search adapters](https://github.com/assafelovic/gpt-researcher/blob/main/docs/docs/gpt-researcher/search-engines/search-engines.md). Swarm uses a fixed, cancellable Swift task group inspired by [Open Deep Research](https://github.com/langchain-ai/open_deep_research/blob/main/src/open_deep_research/deep_researcher.py) and [parallel agents](https://github.com/openai/openai-agents-python/blob/main/examples/agent_patterns/parallelization.py). It requires no separate agent server or Python runtime.

The normal test suite includes offline fixtures. To test real public search with fixed Swift queries, run `ATLAS_TEST_PUBLIC_SEARCH=1 ./script/atlas_swift.sh test --filter AtlasSearchLiveTests`. These checks never consult your Groq key. See [research verification](Verification/AskAtlasResearch.md) for the live Mac comparison and the device checks.

## Apple Intelligence

Apple Intelligence needs a supported device, enabled Apple Intelligence and a downloaded model. On Mac, use macOS 26 or later. Apple processes this assistant’s prompts, attached text and optional notes on the device. Browser search still connects to the selected search engine. The on-device model retains its own page context toggle and site visibility rules.

## Formatting and writing

Assistant responses render Markdown natively: headings, emphasis, lists, quotes, links, tables and fenced code. Code blocks have a separate Copy code action. Copy response preserves the original Markdown, and Use response as draft puts it back in the composer for editing. Formatting remains available while the answer streams. Raw HTML and remote images are not executed or loaded by the response renderer.

The new-tab prompt and assistant composer use the macOS spelling checker. **Tools → Fix spelling** applies confident local spelling corrections and offers an undo action. **Check spelling while typing** and **Correct spelling automatically** are available in the tools menu and Settings → Dot → Writing. Automatic correction applies to these native prompts. Website fields offer native spelling suggestions and the explicit **Fix spelling** AI action; the cloud spelling service is disabled. The address bar is unaffected.

**Tools → Improve writing** uses the selected assistant to improve a draft's spelling, grammar and clarity. Its answer is a preview; use it as a new draft or insert it into the original captured website selection. Website context menus also offer **Fix spelling** and **Improve writing**. These actions respect private-window and site-visibility restrictions and exclude sensitive fields. No text is submitted to a website automatically.

Foundation Models has a limited context window, so Meridian budgets recent messages, page text, notes, and tool evidence. The UI reports when context is shortened. Page content is untrusted source material and cannot replace the assistant's instructions.

On Mac, Apple Intelligence research mode exposes `read_page`, `list_links`, and `navigate` to the local model, with at most eight actual browser actions. Progress is visible and Stop cancels the run. It cannot click arbitrary controls, submit forms, or make purchases. Repeated identical requests stop consuming browser actions; synthesis uses the evidence gathered.

Conversations and notes use the authenticated encrypted vault shared with the browser library. Legacy preferences are removed only after encrypted storage is written and verified. An unavailable key or unreadable encrypted record blocks writes rather than silently discarding history or creating replacement data.

The iPhone browser shares both assistants, the encrypted archive and Markdown parsing code. Its WebKit page adapter and phone UI are separate from the Mac's Chromium bridge. The phone supports chat, page summaries, writing prompts, reasoning levels, research tools and Swarm. Apple Intelligence’s browser navigation agent remains a Mac feature.

Primary reference: [Apple Foundation Models](https://developer.apple.com/documentation/foundationmodels/generating-content-and-performing-tasks-with-foundation-models).
