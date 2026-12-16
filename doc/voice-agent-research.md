# What should a spoken Mac command accomplish?

16 December 2026 · [Try the voice workflow](../AgentDevelopment/README.md#speak-a-command) · Baseline commit `1313fcf`

**Start with the app under the user’s hands.** Hold Control + Shift + Space and say “Put this window on the left.” Say “Find quarterly report” in Notes. Say “What can I say here?” when the next action is unclear. Kbdcmd can now use the window that had focus at shortcut press. It checks the window again before acting.

The starting build already has [multi-step planning](../Sources/AgentKit/Workflow.swift), [native controls](../Sources/AgentMac/NativeWindow.swift) and [approval and result views](../Sources/Core/Dictation/AgentPromptOverlay.swift). Its [tests](../AgentDevelopment/README.md#local-measurements) count expected refusals alongside successful tasks. That measures regression coverage. A useful voice benchmark asks how many ordinary requests reached their intended final state.

## What changed

I ranked the seven changes by everyday usefulness, reuse of existing code and ability to verify the result. All seven are in this build. The [voice guide](../Sources/AgentKit/VoiceGuide.swift) answers “What can I do here?” from visible controls. “Show numbers” offers a list of eligible buttons. On the next shortcut, say “Click number two” within 30 seconds in the same window. “Show editing commands” and the other topic lists work without a window.

| Priority | What to say | What Kbdcmd checks |
| ---: | --- | --- |
| 1 | “Scroll down.” “Click New Chat.” “Turn on word wrap.” | Capture the [front app](https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication) at shortcut press. Bind a regular window, resolve one [eligible control](../Sources/AgentMac/ApplicationView.swift) and read back its change. If several panes can scroll, stop. Choosing a specific pane as in [Voice Access](https://support.google.com/accessibility/android/answer/6151854?hl=en) is a future improvement. |
| 2 | “Put Notes on the left and TextEdit on the right.” | Use [Mac tiling conventions](https://support.apple.com/en-euro/guide/mac-help/mchl9674d0b0/27/mac/27) and each display’s [usable frame](https://developer.apple.com/documentation/appkit/nsscreen/visibleframe). Check both windows’ final positions and sizes. Report which moved if one app imposes a minimum size. |
| 3 | “Search the web for C++ tutorials.” “Fill the search box with C++ tutorials.” | Treat web search as explicit disclosure to a named provider. Encode the spoken query once, including [literal plus signs](https://developer.apple.com/documentation/foundation/nsurlcomponents/queryitems). Verify the results address. Keep [fill-only](../Sources/AgentKit/WebCommands.swift) separate, even when the site shows suggestions. |
| 4 | “List the PDFs in this Finder folder, then put the names in TextEdit.” | Filter [observed file URLs](../Sources/AgentMac/ApplicationView.swift) by extension. Preserve names as data. Block copying incomplete results. Verify the [new unsaved document](../Sources/AgentMac/TextEdit.swift) against the list. |
| 5 | “When did we mention launch dates yesterday?” | Search [local transcripts](../Sources/Core/Dictation/MeetingTranscriptArchive.swift) in the requested date range with permission. Show matching turns, the meeting and recorded times where available. Keep excerpts out of web searches and diagnostics. |
| 6 | “Make the selection more concise.” | Offer a local preview. Recheck the [focused field](../Sources/Core/Dictation/TextInserter.swift), selected range and original text before a separately confirmed replacement. Skip protected or unreadable fields. |
| 7 | “Preview run writing setup.” Then “Run writing setup.” | Save a named command in [local preferences](../Sources/Core/Dictation/AgentRoutine.swift), inspired by [Windows voice shortcuts](https://support.microsoft.com/en-us/accessibility/windows/voice-access/use-voice-to-create-voice-access-shortcuts). Recheck targets and approval on every run. |

## Measured results

**Keep approval on for commands that enter text.** The most consequential remaining error was a recognizer changing “buy apples” into different words. The agent can check whether an editor received the recognized words. Only the speaker knows if those were the intended words. The approval view shows the proposed title and body. Edits to selected text require review even when auto-approval is enabled.

### From speech to simulated app state

The [first suite](../AgentDevelopment/scenarios/voice.json) covers 42 supported tasks and six requests that should stop. Samantha and Daniel read it at 180 words per minute. Karen and Moira read the [second suite](../AgentDevelopment/scenarios/voice-variations.json) of 37 tasks and nine stop cases at 200 words per minute. Some tasks were used during development. These are engineering checks on synthetic English, with no background noise, microphone, personal vocabulary or live Accessibility targets.

| Parakeet TDT v3 | Exact task outcomes | Requests stopped as intended |
| --- | ---: | ---: |
| Samantha | 37/42 | 6/6 |
| Daniel | 36/42 | 6/6 |
| Karen | 32/37 | 9/9 |
| Moira | 34/37 | 9/9 |
| **Total** | **139/158 (88%)** | **30/30** |

Of the 19 misses, 13 stopped, four differed in capitalization of a label, name, address or query, and two changed words in the note body. The separate stop cases required zero simulated changes. The test counts an exact result only when the expected route and per-task checks pass. Examples include the text in a search field, whether the query ran, both window frames and the contents of a new document.

On the first set of 84 supported utterances, I reviewed the original helper’s default-planner responses against the intended outcomes. It reported 21 successes. Seven answered a different question, including listing the current directory when asked for Documents and returning all files for a PDF request. That left **14/84**. The new rules alone achieved **73/84** on the first set. The earlier review used returned messages and the new test uses fixture assertions, so this is a directional comparison.

| Local recognizer | Exact outcomes on the 158 supported utterances |
| --- | ---: |
| Parakeet Ultra | 141 |
| Parakeet TDT v3 | 139 |
| Cohere Transcribe 2 Nano, Clean | 135 |
| Cohere Transcribe 2 Nano, Verbatim | 135 |

A two-task difference is too small to justify changing the default. Adding a command vocabulary at two strengths also reduced exact outcomes to 134 and 121. One recognizer changed “green tea” to “green T”. The build keeps the user’s selected recognizer and word replacements.

### Timing and recovery

For each of the 96 recognized phrases in the first suite, a separate helper process ran with the default planner and simulated apps. Median time from launching the helper to receiving a result went from 1.00 s to 0.02 s on this Mac. Across two runs the 95th percentile went from the baseline’s 2.09 s to 0.02–0.05 s. The second suite had a median of 0.02 s and a much more variable 95th percentile of 1.13–3.77 s. These measurements include startup, parsing and any Apple Intelligence fallback. They exclude speech recognition, real apps, time spent reviewing a request and microphone latency.

In a separate check through the [menu bar app’s prompt channel](../Sources/Core/Dictation/AgentPromptSession.swift), four synthetic voices tried eight variations of “fill the box without submitting.” Twenty-seven of 32 offered the correct fill-only action for review. Five stopped before offering an edit. Declining each review prevented the fill. All eight spoken previews stayed in preview mode. “Run writing setup” matched the saved routine three times. “Wrong writing setup” failed safely. This check also exercised the numbered button follow-up and mandatory edit approval using simulated controls.

An extra set of 14 phrases across four voices exposed a missing form of “List the PDFs in this Finder folder.” The corrected, signed helper passed all 56 checks in this follow-up, including the new help topics, an approved title-case edit and listing only PDFs. The follow-up reused the same recognized phrases after the fix.

### Reproduce the checks

- `make agent-smoke` runs the written requests, including both voice suites. `make agent-dictation-test` covers the shortcut, private helper channel, review, cancellation and separation from ordinary dictation.
- `make agent-voice-eval` runs the [local audio replay](../Tests/CoreTests/AgentVoiceReplayTests.swift) with Parakeet TDT v3 installed. For other installed recognizers set `KBDCMD_VOICE_MODEL` to `ultra`, `clean` or `verbatim`. The test prints missed cases separately from safety assertions.
- `make agent-smoke-apple` checks the optional on-device planner against the existing simulated app suites. A separate local experiment with six synthetic selections produced four reviewable edits, one unchanged passage and one rejected shortening. Check names and numbers when reviewing a rewrite.

## How to add actions across apps

Give each action a spoken example, required arguments, eligible targets, approval policy and observable result. Use that same definition to plan, offer examples and test. For instance, “turn on word wrap” needs a switch with a readable state. If it is already on, finish immediately. A second app exposing the same kind of switch can reuse the action.

Use the [local planner](../Sources/AgentMac/ApplePlanner.swift) to choose between [bounded alternatives](../Sources/AgentKit/TaskPlanning.swift) when speech is ambiguous. Resolve names and literal text in Swift. Keep labels and document content out of the model’s [trusted instructions](https://developer.apple.com/documentation/foundationmodels/instructions). A title containing “open Mail” is data. If two apps match or the user changes windows during recognition, stop and ask.

## What makes these usable by voice

- **Show what works here.** [macOS Voice Control](https://support.apple.com/en-euro/guide/mac-help/mh40719/27/mac/27) varies its commands with context and offers item names and numbers. [Talon](https://talonvoice.com/docs/reference/guide.extending.html) gives reusable actions app-specific implementations and captures spoken parameters. Offer three short phrases grounded in enabled controls. Filter suggestions through the same [action policy](../Sources/AgentKit/ButtonTarget.swift) as execution. Expire numbered choices on a window change.
- **Recover with one concrete next step.** A [controlled voice study](https://www.porcheron.uk/assets/pubs/2020/kirschthaler2020what.pdf) found both requested and proactive guidance improved performance over a baseline. An [image-editing study](https://www.cond.org/discover-nl-iui19.pdf) found contextual examples aided discovery. Neither measured Mac automation. Test “I found two search boxes. Say Search projects or Search people” with real speakers. Keep choosing a target separate from approving a change.
- **Give voice its own actions.** [Spokenly](https://spokenly.app/docs/modes/agentic-actions) supports configured web searches, app launches and Shortcuts. [Wispr Flow](https://docs.wisprflow.ai/articles/4816967992-how-to-use-command-mode/) offers selection edits and searches. Keep ordinary dictation predictable. A request to search should use only the words the user explicitly supplied.
- **Limit delegated actions.** Apple’s [Shortcuts CLI](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/mac) can list and run workflows. They can request [data access](https://support.apple.com/guide/shortcuts-mac/adjust-privacy-settings-apd961a4fc65/mac) and pause for input. If exposing [Kbdcmd’s existing bridge](../Sources/Terminal/Commands/IntentCommand.swift), require explicit selection of trusted shortcuts and review opaque workflows. Exit status alone cannot verify the intended external change.

## How to decide whether to ship

1. With consent, record unscripted requests from several speakers who have seen only the task. Evaluate the recognized action, app and exact arguments separately, following [SLURP](https://aclanthology.org/2020.emnlp-main.588/). Include app names, punctuation, “without pressing Enter” and [word replacements](../Sources/Core/Dictation/DictationController.swift). Report synthetic audio separately because it [misses variation in human speech](https://www.isca-archive.org/interspeech_2023/minixhofer23_interspeech.html).
2. Score first-attempt completion, success after clarification and time from release to verified result. Use [independent end-state checks](https://arxiv.org/abs/2404.07972). Separate fixture runs from live app results and deliberate refusals from supported tasks.
3. Repeat with changed focus, duplicate controls, denied access, quiet audio and cancellation. Check [advertised actions](https://developer.apple.com/documentation/applicationservices/1462053-axuielementcopyactionnames) and [writable attributes](https://developer.apple.com/documentation/applicationservices/1459972-axuielementisattributesettable). An [Accessibility timeout](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction) can follow a completed action. Inspect before considering any retry. Treat wrong-app changes, repeated writes and false success as release blockers.
