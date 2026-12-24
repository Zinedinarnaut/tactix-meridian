# Atlas Workspace verification

Atlas 0.21.1 (34) on Mac and 0.21.0 (33) on iPhone. Checked on 13 December 2026 in Sydney. See the [Workspace guide](../Assistant.md#workspace-in-atlas-021) for the in-app steps and what each provider receives.

## Automated coverage

- The Mac run passed 306 tests across 45 suites. This included the public search checks, the opt-in search and Metal benchmarks, and a test for closing tabs in regular and private windows.
- The live lookup checks returned five web hits, five GitHub repository results, a specific repository README and five Wikipedia results. The Workspace test also read public Wikipedia article text and the Odysseus README.
- `WorkspaceTests` exercises the opt-in research steps, passage selection, cancellation, provider switches, concurrent blind comparisons, one-sided failures and local combination.
- `WorkspaceLibraryTests` covers encrypted profile separation, conflicts across windows, persistence limits, explicit saves, chat-body search and Markdown checkboxes across nested lists and code fences.
- `WorkspaceLayoutTests` checks all five sections at 824 × 576 points in both color schemes, plus editor and research states. The renders use test fixtures.
- `python3 -B iOS/tools/test_core.py` passed 52 tests across five suites. The portable phone suite covers browser core behavior. The shared Workspace tests run in the Mac suite.
- Six installer tests passed, including backup verification and preservation of a previous app for rollback.

To repeat the Mac checks with public search enabled, use the following from the repository root. The live tests send fixed public queries and need no model key.

```sh
ATLAS_TEST_PUBLIC_SEARCH=1 ATLAS_METAL_BENCHMARK=1 ATLAS_SEARCH_BENCHMARK=1 ./script/atlas_swift.sh test -j 4
```

For offline layout checks, set `ATLAS_WORKSPACE_PREVIEW` to an existing output folder and run `./script/atlas_swift.sh test --filter WorkspaceLayoutTests`.

## iPhone Simulator

In a separate test bundle on the iPhone 17 Pro simulator, the GitHub sample found the public Odysseus repository. Apple Intelligence produced a report with a numbered source. Saving, reopening, pinning and installing a new build over the same bundle retained the report. A prompt template opened in the editable chat field without sending it. Tapping a task in Preview updated the Markdown source. These checks used test content and the simulator’s local model.

## Report source check

In the final simulator build, the GitHub sample used just the public owner and repository name for discovery. **Excerpts used for this report** displayed the passages about multi-step research and blind comparisons. Tapping the numbered source opened the correct GitHub project in another tab and left the unsaved report available. Exiting then offered **Keep working** or **Leave and discard**.

## Installed Mac and iPhone

Both signed applications passed verification. Before the first update the installer checked a closed-browser backup. Mac build 33 reopened all eight saved tabs in order, retained every preexisting encrypted record and opened the Chromium cookie store. The UI process remained separate from the Chromium service and its helpers.

In a temporary Mac tab, **Compare** sent a public sample question to the configured Apple and Groq models. Both answers appeared under anonymous labels. **Tie** revealed the model names. **Combine** produced an on-device response. In **Research**, GPT-OSS produced a report with a numbered citation linked to the Odysseus README. The excerpt viewer showed the relevant passages. The test results were discarded and the original eight-tab sequence and selection were checked again.

The physical iPhone 16 Pro reported Atlas 0.21.0 (33) installed in place and a running Atlas process after launch. The direct feature checks above used the simulator and Mac. No model key was copied between devices.

### Final Mac restart

The second closed-browser backup contained seven tabs at the time of the 0.21.1 update. Mac build 34 restored all seven in order with matching identifiers, addresses, titles, pinned flags and selection. Immediately after reopening, both encrypted session files were byte-identical to this second backup. All 31 encrypted records remained present. The signed executable matched the release build ID, Chromium opened the cookie store and the process check confirmed the engine ran in the separate service.

The earlier eight-tab session and the later seven-tab session are both backed up. The restoration checks cannot identify what changed between them. Neither session was merged into the other. The previous two signed Mac versions were also preserved.

## Mac tab and window behavior

The original File menu contained both Close Tab and AppKit’s default Close command. The latter received ⌘W. A disposable two-tab session reproduced the behavior after opening and dismissing Workspace. The window disappeared with both tabs still saved.

Using a single set of close commands across all scenes fixed the duplicate shortcut. A manual check in a disposable session kept both tabs while Workspace was open. Once the sheet closed, ⌘W removed the selected tab and ⇧⌘T reopened it. After opening a second window, ⇧⌘W returned to the first with its two tabs intact. ⌘W in Settings dismissed Settings only.

Repeated launches exposed a second failure. A browser window could have keyboard focus while SwiftUI still reported no browser for that scene. The Mac patch now resolves the receiving window at the instant the command runs, using weak references to regular and private browser windows. A menu title can still take a run-loop turn to refresh. Closing a tab does not depend on that title. Sheets block commands to the browser beneath them.

The window test now launches with the normal app menu. Earlier runs that lost keyboard focus were inconclusive and are excluded. Three fresh launches passed 42 checks in total. Each verified the File menu, sent ⌘T and ⌘W through that test app’s menu, checked the original tab IDs and selection, loaded two local pages and restored both after a Chromium service interruption.

The expanded test passed another 20 checks in one launch. This included opening Settings, checking the Close Window command, dismissing Settings and confirming the browser regained Close Tab with its original selection. Reading menu items before the File menu requested an update could show the previous window’s title. The test now requests the normal menu update first. Direct checks in a foreground test app confirmed the Settings, Workspace, reopen and second-window shortcuts. Use `./script/verify_isolated.sh --swiftui-only --repeat 3` on an active desktop. The automated checks only dispatch commands inside a disposable app.

The Chromium test reproduced a service exit twice when closing six tabs immediately after requesting them. Atlas now lets the creation callback finish before closing a cancelled browser and skips the usual setup for that tab.

An early combined cookie and local storage check failed once. The fixture now confirms both writes before shutdown, then checks the page load, read access, cookie, local storage and private data separately after reopening. The combined failure did not recur in the six final runs. The earlier result alone could not identify which step failed.

Running `./script/verify_isolated.sh --bridge-only --repeat 3` passed 336 checks across three Metal and three software runs. All six kept the active page open during rapid closing, recovered from a service interruption, restored the regular session’s test cookie and local storage and cleared the private session. These runs used disposable profiles.
