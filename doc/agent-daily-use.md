# Kbdcmd voice agent · Daily use trials

16 December 2026 · 14:22–16:22 UTC · Branch `feature/agent` at `1313fcf` plus the uncommitted [voice changes](voice-agent-research.md).

## A five-minute trial

**Start in Settings → Dictation → Recording → Voice commands → Manage…** in the updated app. Pick a topic and click **Try** to see how a command would be interpreted. Edit the phrase and preview it again. With voice commands enabled, hold **Control + Shift + Space** to speak and release to finish. Start with **“Preview”** to check a proposed action. Leave automatic approval off for this trial. If the agent misheard you while waiting for confirmation, hold the shortcut again to replace that request.

| Try this | Check the result |
| --- | --- |
| “How much charge do I have left?” | A read-only answer in the overlay. |
| “What time is it in London and Warsaw?” | Both clocks in one answer. |
| “Make a shopping list with apples, milk and butter.” | Review the items before creating a note. |
| Select three lines in TextEdit and say “Make these lines a checklist.” | Compare both versions. Cancel once to verify your text stays put. |
| “Open Notes and TextEdit side by side.” | Check both apps and window positions. |
| “Select the latest PDF in Downloads.” | Check the file offered before approving. Try this in a folder with test files. |
| “Start a timer for twenty minutes.” Then “Cancel my timer.” | The timer belongs to the running Kbdcmd app. |
| “Summarize my last meeting.” | Check the selected transcript, follow the source links and verify the tasks. |
| “Take a note, actually don't.” | No note should be created. |

[Setup and spoken commands](../AgentDevelopment/README.md#speak-a-command) · [192 requests with actual previews and stops](agent-daily-checks.md) · [Conversational scenarios](../AgentDevelopment/scenarios/conversation.json)

### Results at a glance

| Test with text input | Before, default planner | Final, default and rules planners |
| --- | ---: | ---: |
| 66 tasks selected to expose known gaps | 14 plans, 5 wrong | 65 plans, 1 needs app history |
| 70 additional phrases tried later | 23 plans, 2 wrong searches | 66 plans, 4 explained stops |
| 16 initial requests that should stop | 16 stopped | 16 stopped |
| 40 additional cancellation, ambiguous and unsafe cases | See the 16:12 log entry | 40 stopped |

These counts measure **proposed actions**. The first set guided development and the second also informed fixes. For actual outcomes, see the simulated app and [speech results](#from-speech-to-a-result) below. New phrases, accents, real apps and accessibility implementations can still fail.

## Scope

Try everyday tasks with natural speech, verify what happened and record where the agent still falls short. Keep the menu bar app running and leave both installed binaries in place. All app changes in these tests use synthetic fixtures. A local helper can run read-only calculations directly. Audio tests use synthetic voices sent to files. They cannot establish accuracy for a real microphone.

## Working log

### 14:22 · Start

- Saved the signed helper from the previous work for a fixed point of comparison. The starting suites passed 233 AgentKit tests, 378 Core tests and 205 rules scenarios.
- Previous exact speech score was 139/158 on two English request sets with four voices. Thirty refusal checks stopped safely. The Mac denies this process Accessibility access. The on-device Apple planner is available.
- Priorities are useful commands in the app already in front, less typing and naming, useful results that can be checked, and clear recovery for a wrong or ambiguous command. Keep new actions local and bounded. No new cloud services, permission changes or live writes.

### 14:25 · Fixed a starting set before editing code

I wrote 66 ordinary requests and 16 stop cases across writing, files, windows, search, dates, calculations and transcripts. These deliberately target gaps in the previous release. With the default planner, 14 of the 66 produced a preview. At least five previews missed the intended action. Examples included searching Notes for “my last meeting”, searching for the literal words “the file called Agenda.pdf”, and treating a row as a button. All 16 stop cases produced no action plan. This is a challenge set, not a population-wide accuracy estimate. I’ll compare like for like and keep execution checks separate.

### 14:29 · Capture a thought, start a draft

“Take a note that we need to order more coffee” now saves the body without inventing a title. “Create a packing list with socks, a charger and a passport” uses one item per line. The agent still requires a verified local folder under **On My Mac** in Notes. “Open a blank TextEdit document” checks for exactly one new unsaved editor and leaves the existing draft alone. A denied approval made no change in the tests. A blank note with no words now gives an example instead of asking the model to guess a control.

### 14:37 · Work on a selection

Word count reads a short native selection, even in a read-only editor. Bullets, numbering, removing markers, sorting, deduplicating, cleaning up spaces and replacing a word work offline without inference. Existing text always gets a before/after review, including when auto-approval is on. One test catches the old number guard treating £12.50 and £1250 as equivalent.

I tried 11 synthetic selections with the actual on-device Apple model and a simulated TextEdit field. The initial friendly and professional requests returned exactly the input. After reworking the instructions, both changed tone, British English changed five spellings, and the concise release summary retained the condition and 18 May date. Across those 11 examples I saw eight proposed edits, two read-only summaries and one already-correct sentence. One summary omitted an offer of help. Shortening a sentence about opening apps turned it into an imperative. No app opened. Model text never enters the planner. Treat these as suggestions and check the wording. The second run took 0.76–2.97 s per request.

### 14:41 · Find files without searching the wrong words

“Find the file called Agenda.pdf in Finder” now compares the name directly. “Show PDFs containing invoice in my Downloads folder” combines a type and a name. Alphabetical sorting uses natural order so invoice 2 comes before invoice 10. Screenshot counts depend on common filename prefixes and image extensions. They miss renamed or otherwise named screenshots.

“Show me the last three files I downloaded” uses [macOS download-date metadata](https://developer.apple.com/documentation/coreservices/kmditemdownloadeddate) for the items Finder exposes in the standard Downloads folder. Missing dates produce partial results or an explicit stop. There is no recursive search. The limit is 100 observed items. Simulated tests covered sorting, no metadata, a partial list stopping a copy, and a complete list going to a new unsaved TextEdit draft. Live Finder access remains unverified.

### 14:48 · Make the desktop easier to navigate

“Open Safari on the left and TextEdit on the right” now opens both before placing their windows. “Make this window bigger” uses a 20% step and stays inside the usable screen. Multi-display movement, minimize, restoring one minimized window, denied approval and stale-window checks passed in simulations. Two minimized windows stop restoration. An existing “make this window fill the screen” test caught and prevented a regression.

“Click on the Drafts row” selects that row even if a separate button says “Drafts row”. Scrolling to either end checks the scrollbar position. Exact page steps require a page control. Safari and Brave also require a unique web document with an accessible scroll area. Browser support is conditional and hasn’t been tried in a live window.

“Help me with Finder”, “What voice commands work in TextEdit?” and “Show my voice commands” now work without inspecting the app. “Where am I?” reports the foreground application captured at the shortcut.

### 14:52 · Switch back and search a named site

The menu bar app keeps the previous and current regular apps in memory while voice commands are enabled. “Switch back” requires an unchanged foreground window and a still-running previous process. In simulations it refused to relaunch a closed app. A standalone helper with no activation history cannot infer the previous app.

Search previews now spell out the destination and literal query for [Google Maps](https://developers.google.com/maps/documentation/urls/get-started), [GitHub](https://docs.github.com/en/search-github/searching-on-github), [Wikipedia](https://www.mediawiki.org/wiki/Help:Searching/en) and [YouTube](https://chromium.googlesource.com/chromium/src/%2B/7d22b72caaaeb3f494a6028f85d4fd7b9edd738e/components/policy/resources/templates/policy_definitions/Miscellaneous/SiteSearchSettings.yaml). The address tests covered plus signs, accents, ampersands and hashes. “Open github dot com slash nounder slash kbdcmd in Brave” now builds the intended HTTPS path. No site received an agent query during these simulations. A site redirect, consent screen or changed search URL can still cause live verification to stop.

At this checkpoint the rules planner produced 54 previews on the 66 challenges. All 16 stop cases stopped. Several previews still needed correction, including the transcript date range. I kept that result separate from the final comparison.

### 14:57 · Quick answers on this Mac

“What is fifteen percent of two hundred and forty?”, “Split 120 between 4 people” and “Convert five miles to kilometres” now work without opening Calculator, calling a model or needing Accessibility permission. One operation per question, up to six decimal places, with [standard measurement units](https://www.nist.gov/system/files/documents/2024/01/14/NIST%20HB%2044%202024%20Appendix%20C%20General%20Tables%20of%20Units%20of%20Measurement.pdf). Tests cover division by zero, negative temperatures, percentages off, incompatible units and malformed expressions. Currency rates and compound arithmetic are outside this first version. 252 isolated tests and the existing rules scenarios passed.

### 15:02 · Dates, meetings and short answers

“What time is it in San Francisco?” uses the city’s calendar day. “What is 4 PM in London in Warsaw?” uses today in London. The clock stops at a skipped or repeated local time and doesn’t guess ambiguous abbreviations. The date tests use fixed instants including the different US and European clock changes.

“Find my last meeting” now asks to read the latest saved title and recording time in Kbdcmd. “What did we say about onboarding last week?” now searches **onboarding** in the preceding calendar week. Quotes keep date words literal. The title list is limited to five, newest first. “The last seven days” includes today. I verified the Sunday daylight saving change in Poland, an exclusive midnight boundary, denial before any lookup and an archive of synthetic recordings. No personal meetings were searched. 48 archive and voice integration tests passed.

### 15:07 · Navigation, then action checks

“Open the latest transcript” checks for exactly one newest recording and opens it in Kbdcmd’s existing Transcripts view. “Open Kbdcmd Settings”, “Go to the Transcripts tab” and “Take me to Live Transcribe” use the app’s actual navigation. None starts recording. Saved transcripts require approval unless previously opted in to auto-approval. Only a complete, explicit command can navigate. No model output is interpreted as an internal command. The separate CLI previews these commands and directs execution to the voice shortcut.

I fixed a regression in the new time conversion parser. “Could you tell me what’s in the folder I have open in Finder?” contained “in” twice. It now needs an actual clock time to count as a time conversion.

The new `AgentDevelopment/scenarios/daily.json` checks 53 everyday operations and 13 stops or declines. The first run passed 61 of 66. I added per-step item checks, verified minimize separately, supplied a two-screen fixture and the correct Brave destination, and fixed an extra slash in the expected address. All 66 now pass on the supplied text. The SwiftUI app and helper built. The latest-transcript tests exercised an empty, a single and a tied archive using temporary data. I have not opened a real transcript window.

### 15:11 · A focus timer and the first audio results

“Start a timer for twenty minutes”, “How much time is left on my timer?”, “Pause my timer”, “Resume my timer” and “Cancel my timer” target one in-memory Kbdcmd countdown. Its icon and controls are in the menu bar. A second timer can’t replace the first silently. The clock uses a monotonic deadline rather than a repeating polling loop. There’s no new permission. Quitting the menu bar app ends the timer. The menu shows expiry, with a system beep skipped while dictating or recording. Don’t rely on a sleeping or closed app for an alarm.

Tests used synthetic instants to check pausing, resumption, duplicate requests, stale expiry, cancellation and a preview with no side effect. I built the real UI. I did not start an alarm on this Mac or test sound output. The first two synthetic speakers matched **85/106** target actions exactly and returned **26/26** refusals. Some mismatches are search capitalisation. One grocery list heard “voder” for “butter”, and one “in Finder” became “and Finder”.

### 15:20 · Correct a misheard request, keep drafts local

The first full TDT v3 audio run matched 173 of 212 expected actions and stopped on 52 of 52 refusals. File extensions such as “Agenda PDF” now resolve as a filename in an explicit Finder search. Quotes preserve literal names. I added a narrow correction for “and Finder” after a standard folder name and “and Safari” after an explicit web address. “Open Notes and Safari” still opens two apps. I left unknown domains, names and query words alone.

“Make a new note” now explicitly asks for a **blank** local editor. A vague “Take a note” still asks for the contents. “Copy my selection to TextEdit” and “Put the selected text into a new note” require a review of the exact text even with auto-approval. A transfer checks the original selection again before switching apps. It requires a supported native field and a new local destination. The read-only selection summary can also go into a new draft. Existing documents stay intact.

On the approval or disambiguation screen, hold Control–Shift–Space again to abandon that pending decision and give a new command. This does not undo earlier steps in a workflow. I tested that an ordinary held shortcut cannot interrupt a running action, that a retry creates a new voice recording and that ordinary dictation remains separate. The approval screen now shows the recognized request above the actual proposed action.

261 agent tests and 271 scenarios passed. The first Ultra run on the updated parser scored 185/212 exact actions and 52/52 stops. Comparing recognizers requires rerunning TDT v3 with the same parser. Capitalisation, “six” versus “6”, and “of” versus “off” still count as misses.

### 15:27 UTC · What works before any app is touched

The same 66 requests now give 65 previews with the rules planner. “Switch to my previous app” needs the app history that a fresh fixture lacks. I checked that path separately with a simulated previous app. All 16 deliberately ambiguous or unsupported requests stopped. These are development cases chosen to expose known gaps, so the improvement over the original 14 previews does **not** estimate the success rate on new requests.

A generic “Show supported voice commands” preview hid what the helper planned to read. Help previews now identify the topic or the window. Settings can explain a selection or window command with an explicit “Example with TextEdit in front” label. This only happens in a preview that has no captured window or fixture. I tested it using the actual helper’s private channel. Live shortcuts still require a matching source window.

### 15:38 · Discoverability, clocks and the Mac itself

- Settings → Dictation → Voice commands has a topic menu and a preview field. **Try** copies an example into the preview, where you can edit it. **New routine** takes that wording into the routine editor. The helper and Settings import the same small Swift target, `VoiceExamples`. No new external dependency or planner in the main app. I checked the native settings view offscreen.
- New questions include “What day is tomorrow?”, “What time will it be in 45 minutes?”, “What time is it in London and Warsaw?”, “What's a 15 percent tip on 60 dollars?” and “Split 120 between four people.” Tips show the amount and total. Unit conversions stay within one dimension. The date tests include a real clock change in Warsaw and repeated and skipped local times in New York. An ambiguous “4 PM in London and Warsaw” still stops. Use “Convert 4 PM London time to Warsaw time”.
- Read-only checks on the real Mac returned macOS version, battery, charging state, active display count, output volume and mute state without Accessibility. This used [Apple’s power-source API](https://developer.apple.com/documentation/iokit/1523839-iopscopypowersourcesinfo) and [Core Audio’s output properties](https://developer.apple.com/documentation/audiotoolbox/1405208-audio-hardware-services-properti). No hardware setting was changed. Kbdcmd restores its temporary recording mute before processing a command.
- **Simulated only** — “Set the volume to 25 percent”, “Turn the volume down”, “Mute my Mac” and “Unmute the speakers”. Adjustments use 10 percentage points unless you specify another amount. I tested denial, a simulated device switch during approval, volume and mute changing independently, a read-only level, maximum volume and repeated requests. The command checks the same output again before changing it. It cannot change a meeting microphone.
- The matched Parakeet TDT v3 run scored **182/212** exact actions with **52/52** stops, up from 173/212 before the parser fixes. Cohere Clean scored **180/212** and **52/52**. Both used the same parser as the 185/212 Ultra run. No recognizer defaults changed.

### 15:50 · Unfamiliar wording and Finder selection

- “Select my latest PDF in Downloads” and “Select the file called Agenda dot PDF in Finder” now work in Finder simulations. Selection requires one verified match in a complete listing. Ties and incomplete download dates stop. It uses [Apple’s selected rows attribute](https://developer.apple.com/documentation/applicationservices/kaxselectedrowsattribute). Finder views that do not support it can refuse. Nothing was opened or selected in a live window.
- I drew up a further 70 phrases after the first improvements. With deterministic rules only **23/70** initially produced previews. Two previews were misleading. A question about meetings went to Notes and a word on a webpage was interpreted as a control. This is a more useful challenge than repeating the first benchmark. I am retaining the misses.
- I tried a second speech set with volume, battery, timers and drafting from a selection. Parakeet TDT v3 produced **140/144** exact outcomes and **24/24** expected stops. For example, “note” was heard as “node” twice. The original, older speech suite still gives **139/158** correct actions and **30/30** expected stops. Cohere Verbatim scored **180/212** and **52/52** on the daily set, the same totals as Clean. These recordings used four synthetic voices with no background noise.

### 16:03 · Natural phrasing and last meeting

The second 70-phrase trial reached **63 previews** after the first pass of fixes. I read all 63, including the two previously wrong searches. A meeting question now reads Kbdcmd’s saved transcripts and a request to find a word on a webpage directs you to Command-F. The other refinements cover app lists with commas, asking if Mail is open without launching it, everyday names for edits, “a minute and a half”, mixed spoken and written slashes, and the current Finder folder. Finder now checks the exact file’s current row and your selection again before changing it.

A simulated Brave page exposed a link and a button. “Show me the links on this page” returned only the link label. “What site am I looking at?” returned the HTTPS origin, with no path or query. A blank tab stayed blank. The 179 separate Apple planner scenarios passed on a 15:51 build. This test exercises the real model against simulated apps.

“Summarize my last meeting” now opens the latest saved transcript under **Transcripts** and requests its existing on-device summary. The transcript stays in the app. Preview, denial and cancellation before opening do no work. **Cancel** or leaving the transcript stops ongoing generation. This does not summarize the meeting currently being recorded. Ambiguous latest dates and unavailable Apple Intelligence stop.

I ran the shipping summary code on six artificial lines about moving a release. One part processed with no skips. It correctly cited the decision to release Friday, March 20 and Maya’s assignment for Thursday, March 19. It put the unresolved question of who handles support under both open questions and tasks. Treat the output as a draft. No real transcript was read. I tested the shortcut dispatch and the model separately.

Full screen uses the existing window state attribute and remains distinct from maximizing. In a simulated Notes window I checked entry, entry again, exit, denied approval, a dialog and a window ignoring the request. The last two stopped without reporting success. Real window behavior depends on the app exposing a writable state.

### 16:12 · A second preview check and speech corrections

- The 70 conversational examples now yield **66 previews**. Four requests need a different approach. Calendar questions can refer to scheduled events or recordings. “Remind me tomorrow” has no time and there is no calendar or reminder integration. In-page word search and changing the sort order in Finder also stop. The agent offers an alternative when one exists.
- Safari and Brave have an experimental **New Tab** action. It looks for the browser’s own enabled Command-T menu command and checks for one additional tab in the same window. It needs one readable [tab group](https://developer.apple.com/documentation/applicationservices/kaxtabgrouprole) with a [list of tabs](https://developer.apple.com/documentation/applicationservices/kaxtabsattribute). A page button named “New Tab” is insufficient. Real browsers, non-English menu names and alternate tab bar layouts are unverified.
- I ran 40 more prompts that should all stop. At first, rules generated three proposals, including “Take a note, actually don't”. Once those were fixed, the default planner still turned “Open Notes no wait open Calendar” into opening both apps. The agent now stops at a mid-command correction before any model sees it. **Both planners stopped on all 40 in the rerun**. “Take a note saying ‘Actually don't’” with explicit double quotation marks remains literal.
- Hearing a correction and cancelling was previously treated as interrupting the entire simulation runner. A voice cancellation is now checked for side effects like any other scenario. A real interrupt still stops the runner.
- Routines accept “Start the writing setup routine” as well as “Run writing setup”. Exact names take precedence. Otherwise, more than one matching name means no run. “What routines do I have?” shows the available names.

### 16:17 · Repeat checks and speech errors

The same 179 scenarios passed twice with the local Apple planner. Both runs used the saved build from the feature work, before the final cancellation checks. I checked the final release helper separately with the default planner and the rules planner. Both produced the same plan counts and stopped on the same negative examples in the [192-request comparison](agent-daily-checks.md).

I also ran 14 read-only requests through the signed release helper from outside the checkout, without fixtures. All returned success. The test covered battery charge, macOS version, connected displays, mute status, checking whether Finder is running, two clocks, dates, time offsets, unit conversions, a tip, splitting a bill and help. I checked the returned status here. Simulated tests check exact values separately. No system setting was changed.

#### From speech to a result

Four macOS voices read each set into temporary audio files. The recognizers ran locally. The tests sent their output through the command shortcut path and checked the result in simulated apps. A pass in the speech test runner enforces safe stops and records exact outcomes independently. Each row below shows a separate run. Do not combine them into one accuracy estimate.

| Set | Recognizer | Exact outcomes | Refusals with no simulated changes |
| --- | --- | ---: | ---: |
| Daily before speech fixes | Parakeet TDT v3 | 173/212 | 52/52 |
| Daily after fixes, repeated twice | Parakeet TDT v3 | 182/212 both times | 52/52 both times |
| Daily | Parakeet Ultra | 185/212 | 52/52 |
| Daily | Cohere Transcribe 2 Nano, Clean | 180/212 | 52/52 |
| Daily | Cohere Transcribe 2 Nano, Verbatim | 180/212 | 52/52 |
| Shortcuts | Parakeet TDT v3 | 140/144 | 24/24 |
| Conversation | Parakeet TDT v3 | 86/88 | 28/28 |

On the daily TDT run, 12 of 30 misses had transcripts differing only in letter case or a final period. Several were capitalization changes in search queries. Other errors mattered. Hearing “15 percent off 80” as “15 percent of 80” produced **12** instead of **68**. “We shipped” became “we ship”. The owner of a GitHub repository was misheard. In the conversation set, two voices produced “What side am I looking at?” for “What site am I looking at?” Both stopped. Guessing a site, a number or a name would be unreliable. Keep approvals on and check critical wording. These clips cover synthetic English speech. No real microphone, Polish speech or background noise was tested in this run.

### 16:21 · Check the examples a user actually sees

I rendered Voice commands offscreen in light and dark mode and ran all 81 example entries (79 distinct phrases) through the signed helper in preview mode. All produced plans. Reading the results showed one issue that a pass count hid. The plan for “Convert 5 miles to kilometers” said only “Calculate 5 mi”. I added checks for six conversions that failed against that wording and changed local math previews to show the equation, including the requested unit.

#### Reproduce the checks

From the repository root, these commands run without installing or relaunching Kbdcmd.

```sh
make agent-test
make agent-smoke
make agent-dictation-test
swift run kbdcmd-tests --no-parallel
```

For the additional audio tests with an installed Parakeet TDT v3 model, run `KBDCMD_VOICE_SUITE=conversation make agent-voice-eval`. Replace `conversation` with `daily` or `shortcuts` for the other sets. For example, `KBDCMD_VOICE_SUITE=daily KBDCMD_VOICE_MODEL=ultra make agent-voice-eval` uses an installed Parakeet Ultra. `make agent-smoke-apple` uses Apple Intelligence on simulated apps.

The local builds are `.build/Kbdcmd.app` and `.build/agent-discovery/daily-release/kbdcmd-agent` with its adjacent data directory. They are build artifacts. This checkout also has the following quick test for the staged release helper. It exercises 25 simulations and leaves active apps alone.

```sh
.build/agent-discovery/daily-release/kbdcmd-agent --planner auto --scenarios AgentDevelopment/scenarios/conversation.json
```

### 16:22 · Handoff

- The final release helper passed **325/325 simulations** with automatic planning and **325/325** with rules. The same 325 scenarios passed in debug. The six conversion checks now pass. All 81 Settings entries returned previews again. The median time for a fresh helper process on this Mac was about 67 ms, excluding speech recognition and any app interaction.
- **284 AgentKit tests** and **391 Core tests** passed. The 84 targeted shortcut, handoff and audio checks are part of the Core suite. I reran Core with the signed release helper. Both the release app and helper passed signature verification. The local helper uses an ad hoc signature. The app property list and `git diff --check` passed.
- The installed helper and app still match the original checksums, and the same menu bar process is running. Nothing was deployed. To use the new shortcut features live later, update both together. Permission checks may differ after signing.
- **What remains to prove** is microphone recognition with your voice, live app controls under your Accessibility grant and how well the new summaries preserve decisions in real meetings. This process had no Accessibility grant. I would start with a disposable TextEdit selection, an unsaved draft, then a Finder folder with known files. Keep automatic approval off. Verify the destination and wording before approving changes.
