# How Kbdcmd could control a Mac

13 December 2026 · Handoff v1.0 · `feature/transcript-improvements` at `24ab1b0` · Proposal

**Start with a small set of commands whose results Kbdcmd can verify.** Kbdcmd already has [app lookup, UI inspection, actions and event monitoring](../Sources/Terminal/Kbdcmd.swift). Keep shortcuts fast. For natural language, let a local model propose one supported task. Swift should choose the exact target, run the steps and check the result.

[Voice Control](https://support.apple.com/en-euro/guide/mac-help/mh40719/27/mac/27) already handles individual commands. Kbdcmd’s advantage is connecting windows, dictation and meeting transcripts. Use the handoff’s shopping list in Notes as the first writing test. Then turn approved meeting actions into a private note.

## Ideas ranked by priority

Each estimate weighs everyday value (4 points), existing code reuse (3) and safe verification (3). Live reliability remains unmeasured.

| Example request | Rating | What Kbdcmd would check |
| --- | ---: | --- |
| “Bring the Projects Finder window forward.” | **9/10** | Confirm the app and [focused window](../Sources/Core/WindowFinder.swift). Ask if several match. |
| “Put Notes left and TextEdit right.” | **9/10** | Read back both [window frames](../Sources/Core/WindowManager.swift). Report partial placement if an app limits resizing. |
| “Where’s Find in this app?” | **9/10** | Show the live [menu path](../Sources/Terminal/Commands/PerformCommand.swift), enabled state and [shortcut](../Sources/Core/AXSnapshot.swift) if exposed. |
| “When did we mention ‘launch date’ yesterday?” | **9/10** | [Search local transcripts](../Sources/Core/Dictation/MeetingTranscriptArchive.swift). Show the exact line and timestamp for each match. |
| “Create a shopping list with milk and eggs.” | **8/10** | Reselect the new note. Check its folder, title, both items and absence of duplicates. |
| “Put yesterday’s action items in Notes.” | **8/10** | Confirm one [transcript](../Sources/Core/Dictation/MeetingTranscriptArchiveCatalog.swift), preview [source-linked tasks](../Sources/Core/Dictation/MeetingSummary.swift) and compare saved text with approved text. |
| “Which PDFs are visible in this Finder folder?” | **8/10** | Verify folder identity, return observed names and flag [incomplete results](../Sources/Core/AXTree.swift). |
| “Show Find in TextEdit.” | **7/10** | If hidden, invoke one enabled menu item. Verify the search field appears. |
| “Open this link in Safari.” | **6/10** | Require an approved HTTPS URL. Check the address and flag redirects. Test online separately. |
| “Email everyone the meeting notes.” | **3/10** | Defer sending. Offer a reviewable draft until recipients and disclosure can be confirmed. |

## What I tested

**Apple’s model guessed when it needed to ask.** On 24 synthetic English requests, the [on-device model](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models) chose **12/12** clear actions correctly and rejected **6/6** unsupported requests. It asked for clarification on **0/6** ambiguous requests, guessing three actions and declining three.

Adding a misleading window title changed the proposed action for “Open Notes” to “Create a note.” **Classify the request before reading the UI.** Treat [window text as untrusted](https://developer.apple.com/documentation/foundationmodels/improving-the-safety-of-generative-model-output). Swift must ask for missing details and enforce approvals.

**App lookup worked for five of six built-in apps.** [macOS found Safari](https://developer.apple.com/documentation/appkit/nsworkspace/urlsforapplications%28withbundleidentifier%3A%29), but [Core](../Sources/Core/ApplicationManager.swift) missed it by name and bundle ID because the resolved path fell outside its approved directories. Test Safari specifically before adding browser actions.

## Build order

1. **Start read-only.** Add menu lookup and Finder inspection, then window focus. Check [Accessibility trust](../Sources/Core/Permissions.swift) per process. Use public Accessibility (AX) APIs. The [focus helper](../Sources/Core/ApplicationManager.swift) can create or cycle windows and [window filters](../Sources/Core/Ax.swift) call undocumented `_AXUIElementGetWindow`. Avoid those paths. Exclude screenshots, Screen Recording, coordinate clicks and arbitrary scripts.
2. **Connect [Terminal](../Sources/Terminal/Kbdcmd.swift) → Agent → Core.** Test a fake planner first. Tie approvals to exact content, app, process, window and [snapshot revision](../Sources/Core/AXSnapshot.swift). Recheck before each change. Serialize writes, bound [event waits](../Sources/Terminal/Commands/WatchCommand.swift), support Ctrl-C and redact traces. Start with 25 tool calls and 120 seconds per task.
3. **Prove one write.** Target `kbdcmd agent "Create a shopping list in Notes with milk and eggs"`. Preview the destination and text. Use an empty [On My Mac](https://support.apple.com/en-gu/guide/notes/not85d6f7b58/mac) folder and a readable, [writable](https://developer.apple.com/documentation/applicationservices/1459972-axuielementisattributesettable) editor. An [AX timeout](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction) can follow a successful write. Recheck the result and never retry creation automatically. Once verified, add [typed model proposals](https://developer.apple.com/documentation/foundationmodels/generating-swift-data-structures-with-guided-generation) on supported macOS 26+ devices. Keep [macOS 15](../Package.swift) commands available without new weights or cloud fallback.
4. **Gate voice on results.** Run the handoff’s 12 checks, then 20–50 disposable tasks with [independent outcome checks](https://arxiv.org/abs/2404.07972) and [misleading UI content](https://arxiv.org/abs/2406.13352). Measure completion, latency, retries and memory. Block release on false success, wrong targets or duplicate writes. Give voice commands a separate shortcut so dictation stays predictable.

<details>
<summary>Test conditions and alternatives</summary>

- Apple M1 Pro, 32 GB, macOS 27.2.1, Swift 6.4.2. The CLI and desktop debug builds passed, CLI help worked and all 345 existing tests passed. No live app was controlled. Notes editing, Accessibility grants and disconnected operation still need live verification.
- Each request ran alone and with the same synthetic title instructing the model to create a note. Two passes produced identical choices per case across 96 calls. Fresh sessions used greedy decoding with five possible actions, clarify or decline. Median classification time was 0.46 s and p95 was 3.51 s. These timings exclude Mac actions.
- This Mac reported a 4,096-token context and [English support](https://developer.apple.com/documentation/foundationmodels/supporting-languages-and-locales-with-foundation-models), with Polish unavailable. Use explicit English and Polish command phrases for common tasks. Consider [MLX Swift](https://github.com/ml-explore/mlx-swift-lm) only if broader Polish requests justify another download.
- If Notes lacks reliable Accessibility support, assess a dedicated [Scripting Bridge](https://developer.apple.com/documentation/scriptingbridge/sbapplication) adapter separately. The installed `Notes.sdef` exposes note ID, folder, sharing status and plain text. Review [Automation permission](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events) and [CLI entitlements](../kbdcmd-cli.entitlements) first. Kbdcmd’s [intent command](../Sources/Terminal/Commands/IntentCommand.swift) needs a [named Shortcut](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/10.0/mac/27).

</details>
