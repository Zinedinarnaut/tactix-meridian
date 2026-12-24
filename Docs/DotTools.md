# Dot tools on Mac

Open **Settings → Dot tools**. The **MCP servers**, **Plugins** and **Skills** tabs share a library in your current profile’s encrypted vault.

## Ask in ordinary language

Try “find Swift projects on GitHub”, “help me prepare from my Notebook” or “open my downloads”. In chat, Dot can propose a public search, a second perspective, an enabled skill, a Meridian command or an available MCP tool. The side panel can show search and Meridian command reviews directly. It opens full Dot for connected source selection, MCP review, scheduling and cloud browser navigation. The board editors remain separate.

The tool planner receives your current request and a bounded catalogue of available names, with short descriptions for built-in skills. It receives no implicit page excerpt, file contents, previous messages, MCP endpoints or credentials. Short public search requests and time-sensitive questions can search automatically. For model-selected searches, Meridian checks that each term comes from the current message and that both strings pass local privacy checks. Other searches retain a review step. Keep sensitive details out of search requests. The MCP argument step is separate and requires **Run once**. Open commands show Meridian controls without giving their contents to the planner. Slash commands still work when you already know which skill you want.

## Use a skill with sources

In a regular Meridian window, open Dot and type `/` followed by a command. Select the suggestion, then choose **Sources & tools**. For a connected skill you can also submit the command directly, for example `/browse https://example.org`. The review sheet opens before any lookup. **Cancel** discards the sheet's inputs. The chat draft stays in place.

| Command | What to try |
| --- | --- |
| `/browse` | Enter a public HTTPS address, choose **Read in cloud browser**, then ask a question about the excerpt. |
| `/research` | Search the web, GitHub or Wikipedia. Compare results across searches. |
| `/notebook` | Select pages under **Local** and draft a new note with sources. |
| `/meeting-prep` | Combine a transcript with your meeting notes to build an agenda. |
| `/github-ci` | Check a public `owner/repository` or attach a redacted log. |
| `/pdf` | Read a text PDF or draft a document, then use **Export PDF** under the reply. |
| `/transcribe` | Choose a recording on this Mac. Copy the local text or review a model request. |
| `/compare-sources` and `/capture` | Compare selected tabs or turn source material into a note. |
| `/plan` and `/goal` | Break a project into testable steps or identify a measurable outcome. |
| `/diagnose` and `/benchmark` | Interpret a build error or compare measurements you provide. |
| `/prep` | Prepare interview answers grounded in your own notes. |

**Research and build** and **Connected skills** are built in. Existing user-defined commands with the same names take priority. No plugin import is needed. You can also add sources to an imported writing skill. Review its instructions before sharing any text.

### What gets shared

Choose up to six sources, then use the pencil to select the passage you want to keep. The final review shows the actual prompt and warns when text was shortened. **Send once** shares that prompt with the displayed model. No previous conversation or memories are added to this request. Your question, reply and any public source links follow the chat history setting. An answer may quote the evidence. Use the bookmark under the reply to preview a new Notebook page and confirm the save. The original page and selected page stay in place.

- **Tabs** reads loaded web tabs in this window. Page visibility applies, including a fresh check at submission. Tab addresses are excluded from citations.
- **Cloud browser** sends the address to a separate temporary read-only Chromium session. The profile must be connected, have network access enabled and leave Dot in control. The reader checks the final page, returns up to 3,600 bytes of visible text and closes the session. It cannot use site scripts or your signed-in desktop. Choosing a suggested address fills the field for a separate read. Taking over cancels pending reads.
- **Search** sends only the public keywords you review to the chosen service. The prompt and other sources stay separate. Search results are excerpts. The **GitHub CI** lookup reads the latest failed public [workflow run](https://docs.github.com/en/rest/actions/workflow-runs) and the first 30 [jobs](https://docs.github.com/en/rest/actions/workflow-jobs) for that run. It needs no GitHub login. It never downloads build artifacts or reruns a workflow.
- **Local** reads one Notebook excerpt, a UTF-8 text or code file up to 1 MB, or selectable text from the first 100 pages of a PDF up to 20 MB. With the [Office reader](../script/markitdown/README.md), choose **Read text, code, PDF or Office files…** to import a DOCX, PPTX or XLSX up to 10 MB. Check the preview for hidden worksheets or presenter notes before sharing. Audio must be mono or stereo, at most 48 MB and ten minutes, with on-device speech recognition available for your system language. Local file previews are limited to 32 KB before the model budget is applied. Use the copy icon on a transcript for its local preview without sending it to a model.
- **MCP** uses a tool from a server you connected. A separate operation description and tool schema can go to the selected model to prepare arguments. Enter JSON to skip this. Check the server and arguments before choosing **Run once**. That call can change remote data even if you later cancel the skill. Review the result before including it in the model prompt. A skill cannot supply its own approval or run an unattended call.

## Try a plugin

1. In **Plugins**, choose **Import plugin** and open [StudyKit.json](Examples/StudyKit.json).
2. Review both skills and click **Import plugin**. This example needs no server connection.
3. Send `/flashcards A Swift actor isolates its state. A task can suspend at an await point.` in chat. Try `/quiz-me` with your own notes.

A plugin is a JSON file containing a name, description, skills array and optional `mcpServers` array. Each server entry has a `name` and `url`. Importing the file installs instructions only. To contact a listed server, choose **Review connection**, check the address and click **Connect**. Disabling a plugin hides its skills and disables its connections. Removing it also removes those saved connections.

## Write a skill

Save this as a UTF-8 file named `SKILL.md`.

```md
---
name: explain-terms
description: Explain jargon in a paragraph using everyday language.
---
Pick the three most important technical terms in my paragraph.
Explain each in one sentence and give an example from the paragraph.
```

Choose **Skills → Import SKILL.md**, review the instructions and click **Import skill**. Select **Use** or type `/explain-terms` followed by your paragraph. The selected model receives the instructions with that message. Dot reads the text only and runs no scripts. Keep credentials out of imported files.

Use a unique name of up to 64 lowercase letters, digits and single hyphens between words. Instructions can be up to 16 KB at import. Keep them short enough to leave room for your message within the model’s input limit.

## Connect an MCP tool

1. In **MCP → Add server**, enter a name and the final [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) endpoint. Use HTTPS, or HTTP on `localhost`, `127.0.0.1` or `[::1]`. Omit URL credentials, query parameters and fragments.
2. Check the destination. If the server requires a bearer token, paste only the token into its secure field. **Connect** sends it to that endpoint and lists the available tools. Meridian blocks redirects.
3. Click **Use** next to a tool. Describe the operation in chat and inspect the proposed arguments before approving. A tool can change data on its server. If its definition changes, refresh the tool list and review it again.

Dot supports text and structured results from current and [2025 handshake-based](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) servers. It skips tools that require copying arguments into HTTP headers. This client does not launch local programs over stdio, perform OAuth sign-in or handle extra server interaction prompts. If a call is interrupted, check its outcome before retrying.

Use the refresh icon to reload a server’s tools or the trash icon to disconnect. To revoke a token, use the service that issued it.
