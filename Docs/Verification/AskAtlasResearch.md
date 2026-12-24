# Ask Atlas research verification

Checked on 13 December 2026 (Sydney). Atlas 0.20.1, build 32.

## Automated checks

- `ATLAS_TEST_PUBLIC_SEARCH=1 ATLAS_SEARCH_BENCHMARK=1 ATLAS_METAL_BENCHMARK=1 ./script/atlas_swift.sh test -j 4` passed all 288 Mac tests in 41 suites, with no skips. The default run enables 285 tests and skips the live lookup and the two synthetic performance checks.
- `ATLAS_TEST_PUBLIC_SEARCH=1 ./script/atlas_swift.sh test --filter AtlasSearchLiveTests` checked four real public queries without an account or model key. Swift queries returned five web results, five GitHub repositories, one public README and five Wikipedia entries.
- `python3 -B iOS/tools/test_core.py` passed 52 portable phone core tests. The shared assistant tests run in the Mac suite. Xcode also compiled the native iPhone app.
- `AtlasResearchTests` covers migration, request sizing, profile preferences, search consent, independent worker overlap, ordered synthesis, cancellation, rate limits and saved-chat boundaries.
- `AtlasSearchTests` exercises search parsing, fixed destinations, markup, errors, decimal calculations and source links. A regression case replays the exact citation style produced in the first live comparison, including adjacent full-width brackets.
- `ResearchLayoutTests` checks the 330-point Mac panel. Set `ATLAS_RESEARCH_LAYOUT_PREVIEW` to an existing output directory to render synthetic light and dark previews without a user profile.

## Live Mac check

In a new Atlas tab, choose **Explore GitHub**, enable **Swarm** and send the prefilled query. During the 0.20.0 check the answer displayed the analyst and reviewer status, a comparison, and five sources. Expanding them showed the same five repository names in the same order as the public API. Selecting the second source opened the correct GitHub repository in Atlas. The test used the existing in-app Groq connection.

The initial answer used full-width citations such as `【1】【2】【5】`. Build 32 recognizes these, square brackets and comma-separated source numbers. It only links numbered entries that have a real provider URL. It keeps inline code and copied Markdown intact.

In 0.20.1 the saved comparison reopened from the encrypted chat archive. Clicking the inline `【2】` opened the same repository as the second source button. The verification tabs were closed and the previous tab selection restored.

## Installation checks

The Mac app and bundled Chromium host passed signature verification. The browser restored its saved session and the Chromium helpers opened the website cookie store. Atlas 0.20.1 was installed in place on an iPhone 16 Pro. The device reported build 32 and the running Atlas process. The Mac and iPhone use the same search and model code. Installing the iPhone build does not transfer a Groq API key or confirm a live model response on the phone.
