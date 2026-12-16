# Testing kbdcmd-agent

Run these commands from the repository root on macOS 15 or later. They build a separate executable and simulate the Notes task entirely in memory. No permission grants, model downloads or app restarts are needed.

```sh
make agent
agent=.build/debug/kbdcmd-agent
"$agent" --doctor
"$agent" --dry-run "Open Notes and create a shopping list with milk and eggs"
"$agent" --fixture notes --trace "Open Notes and create a shopping list with milk and eggs"
```

The preview shows the exact title and two items. The simulation verifies activation, creation and text insertion separately. Try `--fixture stale` or `--fixture no-effect` with the same request to see how the agent stops when a target changes or a write cannot be confirmed.

For TextEdit, select the TextEdit fixture. The simulation checks that the original documents stay intact and exactly one new document has the supplied text.

```sh
"$agent" --planner apple --fixture textedit --trace "Open TextEdit and write Hello world"
```

## Speak a command

1. Run `make agent-install` to install the helper and its data under `~/bin`. Use `make setup` once to install and launch the updated menu bar app. For later agent-only changes, rerun `make agent-install`.
2. In **Settings → Dictation → Recording**, enable dictation and **Dictate agent commands**. The second switch defaults to off. If **Control + Shift + Space** is already your dictation shortcut, change that binding first.
3. Hold **Control + Shift + Space** until the overlay shows **Agent**, say “Open Calculator” and release. Opening a built-in app can run immediately. Try “Open TextEdit and write Hello world” to review the exact text before approving a new unsaved document.
4. To stop, use your cancel shortcut (Escape by default) or click **Cancel** while the agent is working. Completed steps stay in effect.

**Auto-approve agent commands** is off by default. The switch persists across launches and skips prompts for actions including typing, clicks, transcript lookup and website navigation. A misheard command can take effect immediately. Replacing a selection, changing a Telegram draft and sending always require a separate review. If multiple search boxes match, automatic approval stops and asks you to name one in your next command. With automatic approval off, you can choose a field and review the text before inserting it.

For [Telegram on macOS](Telegram.md), start with **“Show Telegram commands”**. In the app, try **“Show numbers”**, **“Show the grid”** or **“Show my unread chats”**. Hold the shortcut again to answer a Telegram review or a numbered choice. The app and helper use version 2 of the private voice protocol, so rebuild both together.

### Try speaking in context

Hold **Control + Shift + Space** for each turn. Speak normally, without saying quotation marks. To inspect the proposed actions first, start with **Preview**. A preview checks the plan without activating apps or executing the task. An app still needs to expose the controls when the task runs.

| Say | What to expect |
| --- | --- |
| “What can I say?” or “What apps can I open?” | Examples or available app names. “List apps” shows only running apps. |
| “Show window commands” or “Show editing commands” | Short lists of examples. You can also ask for file, transcript or search commands. |
| “What can I do here?” | Suggestions based on controls the front window exposes. Try “What can I do on this page?” for a Brave web page. |
| “Show numbers” then “Click number two” | A list of up to 12 enabled, uniquely named buttons. Choose on the next shortcut within 30 seconds in the same window. Kbdcmd looks up that label again before pressing it. |
| “Is word wrap on?” then “Turn on word wrap” | Read the state of a named switch, then change it only if needed. |
| “Search Notes for project updates” | Use the Notes search field. Say “Type project updates in the search box” in the active app to fill an empty field without submitting. |
| “Open Notes and TextEdit side by side” | Open both apps and arrange their regular windows on the main display. “Put this window on the left” uses the current display. |
| “List the PDFs in Finder then put the results in TextEdit” | Filter file names Finder exposes and check the new unsaved document. A partial list stops the handoff. “Count the PDFs in my Downloads folder” opens that standard folder first. |
| “Write a note called Weekend with the text Pick up milk” | Preview the title and body before creating a local note in Notes with default approval settings. |
| “When did we mention launch dates yesterday?” | Look up a phrase of 4–120 characters locally and show up to five matching transcript lines with available timestamps. Results stay in the overlay. |
| “Make the selected text uppercase” or “Proofread the selection” | Show the original and proposed text for review. The field, selection and text must still match. Proofreading and shortening require on-device Apple Intelligence. Case changes, joining lines and dictated replacements run locally without a model. |
| “Search the web for hiking trails” | Send that query to Brave Search in Safari. Name Google or DuckDuckGo to choose a different engine, or add “in Brave” to use Brave Browser. Filling a page search box in Brave leaves it unsubmitted. Sites can still receive queries while you type. |

For an unnamed target, keep the same app and window in front from shortcut press through approval. An unrelated utterance starts a new task. Except for numbered buttons and a pending review or choice, references such as “it” refer to a target within the same request. Protected text, unsupported controls and ambiguous targets can stop a task. If you see a partial result, check the app before repeating the request.

### A daily voice trial

Try one request at a time. Use **“Preview”** before a request to check the plan. While waiting for an approval or a choice, hold **Control + Shift + Space** again to answer a supported prompt or speak a replacement. For Telegram, say **“Approve action”**, **“Confirm send”** or **“Cancel”** as shown in the overlay. Steps that already ran stay in effect.

| Situation | Try saying | What to check |
| --- | --- | --- |
| Getting started | “How much charge do I have left?” or “What time is it in London and Warsaw?” | Read the answer in the overlay. |
| Capturing an idea | “Take a note that we need to order more coffee.” | Check the words before saving to Notes. |
| Editing selected text | “Make these lines a checklist.” or “Summarize my selection in a new TextEdit document.” | Check the proposed text. A draft leaves the original selection intact. Summaries require Apple Intelligence. |
| Finding a download | “Select the latest PDF in Downloads.” | Finder must expose the files and a unique most recent match. The agent selects the file without opening it. |
| Browsing | “Open a new tab in Safari.” or “Show me the links on this page.” in Brave | The browser must expose the relevant tab group or page controls. |
| Focusing | “Start a timer for twenty minutes.” Then “How much time is left on my timer?” | The menu bar app keeps one countdown in memory. Say “Cancel my timer” to clear it. Quitting Kbdcmd ends the timer. |
| After a call | “Summarize my last meeting.” | Kbdcmd opens the most recent saved transcript for review and summary. Check the source text before relying on an assignment. |

Review names, numbers and addresses before approving. Speech can change “off” to “of” or spell a site incorrectly. The [trial notes](../doc/agent-daily-use.md) include failures and [the preview comparison](../doc/agent-daily-checks.md) shows the exact wording tested.

### Save a routine

Open **Settings → Dictation → Recording → Voice commands → Manage…**. Pick a topic and click **Try** to preview a phrase. Edit the command or click **New routine** to start with that wording. Enter a short name such as **Writing setup** and a command such as **Open Notes and TextEdit side by side**. Click **Preview**, then **Save**.

Say **“List my routines”**, **“Preview run writing setup”** or **“Run writing setup”**. The app matches the whole spoken name, ignoring case. A routine saves its name and command in local preferences. Avoid saving secrets. Every run resolves the targets and applies current approval settings. Routines cannot call other routines.

### Test voice input

The command uses the selected dictation microphone, speech model and word replacements. Spoken approvals use the original recognition result before replacements or routines. Kbdcmd handles its own navigation, the Telegram grid and countdown directly. It passes other requests over a private pipe to `~/bin/kbdcmd-agent`, keeping the prompt out of the clipboard and process arguments. Voice commands use the default planner. The usual dictation shortcut keeps its own hold or toggle behaviour. Finish hands-free dictation before starting a command.

If a command needs Accessibility access, check **System Settings → Privacy & Security → Accessibility** for Kbdcmd and the signed helper. A grant for Terminal alone may not cover an app-launched command.

Run `make agent-dictation-test` to exercise shortcut handling, prompt delivery, approvals and cancellation with simulated targets. This test does not need a microphone or Accessibility access.

`make agent-smoke` includes [voice](scenarios/voice.json), [alternate wording](scenarios/voice-variations.json), [daily tasks](scenarios/daily.json), [shortcuts](scenarios/shortcuts.json), [conversation](scenarios/conversation.json) and [Telegram](scenarios/telegram.json) scenarios. The first fixture represents the front app. These checks use text, verify the simulated result and run offline.

For a separate speech recognition evaluation, run `make agent-voice-eval` with Parakeet TDT v3 installed. The optional `KBDCMD_VOICE_MODEL` variable accepts `ultra`, `clean` or `verbatim` for the other local recognizers. Use `KBDCMD_VOICE_SUITE=conversation make agent-voice-eval` for conversational requests. The other additional sets are `daily`, `shortcuts` and `telegram`. Four macOS voices synthesize speech to temporary files. The test runs the dictation recognizer and shortcut routing, then submits recognized text to the rules planner in simulated apps. It reports exact task matches and separately checks that refusal cases caused no app changes. Read the [voice research and results](../doc/voice-agent-research.md) for limitations.

## Plan a task across apps

Start with a preview. It lists the goals without reading a window or folder. Goals marked `[approval]` ask for confirmation by default in a live run. Then run the same request against a simulated workspace.

```sh
task="Open Finder then list the current folder and put the results in a new TextEdit document"
"$agent" --dry-run "$task"
"$agent" --fixture finder,textedit --trace "$task"
```

The simulation activates Finder, reads its visible file names and verifies that the new document contains one name per line. One of the fixture names looks like an instruction. It stays literal text. For a live task, return to your terminal to check the destination and exact contents before approving the write.

| What to try | Fixtures | Request |
| --- | --- | --- |
| Name a local note | `finder,notes` | `List Finder folder then create a note titled "My files" with the results` |
| Launch two apps | `maple,harbor` | `Open Maple Studio and Harbor Desk` |
| Copy a short field | `harbor,textedit` | `Read the "Project" field in Harbor Desk then copy it to a new TextEdit document` |
| Use a control after writing | `textedit` | `Open TextEdit and write "A then B" then show Find` |
| Act on a named button | `chatgpt` | `Locate "New Chat" in ChatGPT and click it, then inspect it` |
| Fill a website search box | `brave` | `Open https://example.test/ in Brave then inspect the page then type "demo" into the search box` |
| Specify an order | `notes,textedit` | `Before opening Notes, inspect TextEdit` |

Use `then` or a semicolon between explicit goals. Quote labels, note titles and literal text with double quotes, especially when they contain words such as “then” or “and”. Short references like “inspect it” use the previous goal's app or page. “The results” uses the latest list, inspection, lookup or field read. Only a new unsaved TextEdit document or a new, titled local note can receive those results. Empty, incomplete or oversized results stop the copy. The document limit is 1,800 UTF-8 bytes.

You can also describe the outcome. On a Mac with Apple Intelligence available, try the [on-device planning scenarios](scenarios/planning.json).

```sh
"$agent" --planner apple --fixture finder,textedit --trace \
  "Create a new TextEdit document containing the file names in the current Finder folder"
"$agent" --planner apple --scenarios AgentDevelopment/scenarios/planning.json
```

Swift builds a short list of permitted goals from the named system apps, actions and data source. The model proposes an order using only those goal IDs. Swift rejects missing, repeated, invented or inconsistent goals and binds any quoted note title itself. For a rephrased single action, Swift identifies the app and replaces quoted arguments with placeholders before asking the model to choose an intent. It restores the original values only for a matching interpretation. A new app named in a later clause takes precedence over the earlier target.

One task can contain up to six goals. All share the same 48-call and 120-second limits. The runtime checks the whole plan, app identities and required Accessibility access before the first change. Review live CLI requests in an interactive terminal and spoken requests in the dictation overlay. The agent observes controls as each goal starts and verifies each change before continuing.

A refusal, stale target, failed verification or incomplete intermediate result stops the task. Earlier changes remain in place. Check the per-goal `steps` in `--json` output before retrying.

## Describe an outcome

When Apple Intelligence is available, name an app and describe what you want to achieve. These commands exercise the on-device model with simulated windows. They require no Accessibility access.

```sh
"$agent" --fixture notes --trace 'Find my notes about the quarterly report.'
"$agent" --fixture harbor --trace 'In Harbor Desk, make long lines wrap so I don’t have to scroll sideways.'
"$agent" --fixture folio --trace 'Enable ligatures in Aster Folio.'
"$agent" --fixture folio --trace 'In Aster Folio, enable line numbers under Editor in Display then turn it off'
"$agent" --fixture folio,textedit --trace 'Set the title in Aster Folio to "Fresh notes" then read it back then put it in a new TextEdit document'
```

| What the request needs | How the agent checks it |
| --- | --- |
| A search by topic | The query comes from your words. Quote it for exact wording. A request to find items submits a native search. Append `without submitting it` to fill only. |
| A preference | The requested state needs a matching switch, or a specific choice in a dropdown or radio group. An already satisfied control is verified without a press. |
| A hidden setting | The agent can expand a named section. Without a section name, the local model can choose a relevant group such as **Typography** for **Ligatures**. |
| A follow-up | `Turn it off` rechecks the switch just verified. `Read it back` rechecks the same field and the text just inserted. The reference stays in the same window and expires with this request. |

Watch for `expand`, `verify` and a new `resolve_target` in the trace. The agent takes another look after each expansion. It can follow one branch up to three expansions deep and consider up to six collapsed sections per decision. An unrelated section, an ambiguous setting or an unverifiable result stops progress. A section the agent expanded can remain open after a later refusal or failure.

In live use, give the installed app name and start with `Open` if it is closed. Use `--dry-run` to see the proposed scope and `--trace` to follow the decisions. The app must expose usable Accessibility controls. If the agent cannot establish a match, try `Inspect` followed by an exact quoted label. Arbitrary button presses, data destinations and executable commands cannot be inferred from window text.

## Choose when to confirm

| Action | Default live behavior |
| --- | --- |
| List, inspect, locate or look up a menu | Runs without a prompt |
| Open a supported built-in app, show TextEdit Find or toggle the Finder sidebar | Runs without a prompt |
| Launch or focus a third-party app, press a named button, open a website, fill a search box or run a native search | Review the target and type `yes` |
| Read a named field, change a native control, expand a section, scroll or reveal search | Review the field or control and type `yes` |
| Write a new TextEdit document or a local note | Review the destination and exact text |
| Move windows, open a standard Finder folder or search saved transcripts | Review the target and action |
| Edit a Telegram draft, choose a context action, change a switch or read aloud | Check the target and say “Approve action” even with auto-approval enabled |
| Send an existing Telegram draft | In the open chat say “Send this draft” and review the recipient and text. Say “Confirm send” separately. |
| Replace a selection in a native text field by voice | Review the original and replacement, even with auto-approval enabled |

These defaults apply to both planners. For example, `--planner apple "Open Calculator and TextEdit"` runs without asking you to approve the model's interpretation. If an inferred plan includes a protected action, you review the plan first and the exact operation once the target is known.

In Terminal, add `--auto-approve` to a trusted request to skip routine confirmation prompts, including resolved text from a prior goal. Protected reviews still apply. The flag expires when the command ends. The [voice setting](#speak-a-command) applies only to commands spoken through Kbdcmd. Both modes keep Accessibility requirements, action restrictions and target verification in place. `--trace` prints `auto_approved` at each skipped prompt. Without the flag, a live CLI workflow that needs approval requires an interactive terminal before the first goal can run.

```sh
"$agent" --dry-run 'Open Brave Search then type "kbdcmd" into the search box'
"$agent" --fixture brave-blank --trace --auto-approve 'Open Brave Search then type "kbdcmd" into the search box'
```

## Watch the agent use the UI

Give the same goal to three starting states. The simulation makes no changes to TextEdit. Use `--planner rules` to exercise the loop without Apple Intelligence.

```sh
for fixture in textedit textedit-button textedit-visible; do
  "$agent" --planner apple --fixture "$fixture" --trace "Show Find in TextEdit"
done
```

| Simulated starting state | Expected behavior |
| --- | --- |
| TextEdit is in the background with Find in its menu | Activate TextEdit, inspect the menus, invoke Find and verify the search field |
| An enabled Find button is visible | Use the button directly and verify the search field |
| The Find bar is already visible | Verify the goal without pressing anything |

Use `Inspect` for a read-only overview and `Locate` for a named control. Neither command activates the app. A search checks labels within the traversal budget before limiting output to 32 entries. An unavailable or disabled window control prompts a menu search. The CLI flags truncated results.

```sh
"$agent" --fixture notes "Inspect Notes"
"$agent" --fixture mail --trace "Locate Move to Inbox in Mail"
"$agent" --fixture finder --trace "Show sidebar in Finder"
"$agent" --fixture finder-visible --trace "Show sidebar in Finder"
```

## Work with native controls

Use **Search** when you want the agent to run a query. **Type** and **Fill** leave the query in the box unless you explicitly add **and search**. Compare these requests in simulated Notes.

```sh
"$agent" --fixture notes --trace 'Open Notes and search for "quarterly report"'
"$agent" --fixture notes --trace 'Open Notes and put "quarterly report" in the search box, and search'
"$agent" --fixture notes --trace 'Open Notes and put "quarterly report" in the search box, but don’t search yet.'
```

The first two runs use `runSearch`. After approval, the agent fills an empty field or reuses the exact same query. It checks the app, window, field and query before `submit_search`. It uses the field’s [Accessibility confirmation action](https://developer.apple.com/documentation/applicationservices/kaxconfirmaction) or its own linked Search button. A different existing query, an ordinary text field or a missing confirmation control stops the request. An uncertain submission is never retried. Success means the app acknowledged the search and the query matched on readback. The agent does not read the results or count matches.

The third run uses `typeSearch`. It stops after checking the text. Apps can still search or transmit suggestions as you type. Website search in Brave remains fill-only.

Try preparing a query in three unfamiliar apps. These fixtures share one resolver with the Mac adapter. Each begins with a different interface.

```sh
"$agent" --fixture maple --trace 'Open Maple Studio and put "quarterly report" in the search box, but don’t search yet.'
"$agent" --fixture quarry --trace 'Type "quarterly report" into the search box in Quarry Journal'
"$agent" --fixture harbor --trace 'Fill the search field in Harbor Desk with "quarterly report"'
```

Maple Studio has a **Search** button. Quarry Journal offers **Edit → Find → Find…**. Harbor Desk already has a search field. The first two runs reveal the field and inspect the window again. All three require an empty, writable box, insert the exact text once and read it back.

| Request | Fixture | What the agent checks |
| --- | --- | --- |
| `List menus in Quarry Journal` | `quarry` | Top-level menu names |
| `List the "Edit" menu in Quarry Journal` | `quarry` | Paths under the specified menu, up to 32 entries |
| `Invoke menu "Edit > Find > Find" in Quarry Journal` | `quarry` | Only a Find or Search path that reveals a search box |
| `Show the search box in Maple Studio` | `maple` | The box is visible. No text is entered. |
| `Type "draft" into the "Search projects" search box in Cedar` | `two-fields` | Exact label when more than one field is present |
| `Locate "Project" in Harbor Desk` | `harbor` | Only the matching field's role and state. Field and row labels stay private. |
| `Type "Atlas" into the "Title" field in Harbor Desk` | `harbor` | The field is empty before the write and matches the text afterward |
| `Read the "Project" field in Harbor Desk` | `harbor` | One named field, read after approval |
| `Turn on "Word wrap" in Harbor Desk` | `harbor` | Current state before pressing and the requested state afterward |
| `Select "Compact" in Harbor Desk` | `harbor` | A radio button or tab exposed as a radio button |
| `Select "Compact" from "Layout" in Harbor Desk` | `harbor` | One named dropdown, one enabled option and the resulting selection |
| `Scroll down in Harbor Desk then select the "Drafts" row` | `harbor` | One vertical scrollbar moves by up to 20% of its range, then the named row is selected without opening it |

Use the exact installed app name or bundle identifier in a live command. A closed app needs an explicit `Open` step. Start with `--dry-run` to check the plan. It cannot establish which controls the window will expose. Remove `--dry-run` to try the command and review each proposed change.

```sh
~/bin/kbdcmd-agent --dry-run 'Open Notes and put "quarterly report" in the search box, but don’t search yet.'
~/bin/kbdcmd-agent --dry-run 'Open Slack and put "quarterly report" in the search box, but don’t search yet.'
```

Native field operations are limited to one line of at most 1,024 UTF-8 bytes. Requests reject control and formatting characters, including the zero-width joiner in some emoji. Existing text is preserved. Secure fields, document bodies, web content, dialogs and known sensitive targets are excluded. Some apps draw their own controls or expose only web content. When a control is unavailable, the agent stops. It does not use a screenshot, clipboard, simulated keystroke or click by coordinates.

The agent can wait for up to three further observations when a window or control is loading. If several search boxes have distinct labels, a live interactive run can ask you to choose one by number before approval. With `--auto-approve`, duplicate matches stop the task. A write with an uncertain result is never retried.

## Press a button in another app

These fixtures simulate a chat app and a media player. Each invocation starts from the same state and leaves running applications alone.

```sh
"$agent" --fixture chatgpt "Inspect ChatGPT"
"$agent" --fixture chatgpt --trace 'Locate "New Chat" in ChatGPT'
"$agent" --fixture chatgpt --planner apple --trace 'Click "New Chat" in ChatGPT'
"$agent" --fixture player --trace "Press Play in Example Player"
"$agent" --fixture player-unchanged --trace "Press Play in Example Player"
```

The player changes **Play** to **Pause**. The unchanged player deliberately returns `verification_failed` after one simulated press. The agent never repeats an uncertain click.

For a **live** test, check `--doctor` in your terminal. `List apps` includes the bundle IDs of running third-party apps installed directly in `/Applications` or `~/Applications`. Use the installed filename without `.app` or the exact bundle ID. You can also use `Open`, `Inspect`, `Locate` and `Where is` with those targets.

```sh
~/bin/kbdcmd-agent --doctor
~/bin/kbdcmd-agent "List apps"
~/bin/kbdcmd-agent "Inspect ChatGPT"
~/bin/kbdcmd-agent 'Locate "New Chat" in ChatGPT'
~/bin/kbdcmd-agent --dry-run 'Click "New Chat" in ChatGPT'
~/bin/kbdcmd-agent --trace 'Click "New Chat" in ChatGPT'
```

1. Pick a running app and check the label with `Inspect`. The fixture is illustrative. A real app may use different labels, localized names or keyboard shortcuts. A menu match from `Locate` is read-only.
2. Use one **button** label, including punctuation. Matching ignores case. If the app is closed, `Open ChatGPT and click "New Chat"` requests permission to open it. Return to the terminal to review the button separately.
3. Check the target app, process, window and label before typing `yes`. An unrecognized label can have side effects. Known sensitive actions such as sending, deleting and payment are blocked. Only approve actions you understand.
4. The agent activates the app if needed, rechecks the original window and control, and issues one Accessibility press. An observed change to the button, a newly visible search field, a new window or a sheet can confirm a UI response. A success does not prove a separate business outcome. For a partial result, check the app before deciding whether to try again.

Native button commands require one enabled button in a regular window. They stop on duplicate matches, inaccessible controls, incomplete searches or changed targets. They skip documents, web pages, rows, secure fields, dialogs and system window controls. Apps whose interface lives inside a web view may expose only their native toolbar. There is no coordinate or keyboard fallback.

## Use a website in Brave

Start with the built-in page. These commands exercise the same control selection, approval checks and verification as the live adapter, using only simulated data.

```sh
"$agent" --fixture brave "Inspect page in Brave"
"$agent" --fixture brave-blank --trace --auto-approve 'Inspect the page in Brave then type "kbdcmd" into the search box'
"$agent" --fixture brave-focused --trace --auto-approve 'Open Brave Search and fill its search box with "kbdcmd"'
"$agent" --fixture brave-incomplete --trace --auto-approve 'Open Brave Search and fill its search box with "kbdcmd"'
"$agent" --fixture brave --trace 'Type "kbdcmd" into the search box in Brave'
"$agent" --fixture brave --planner apple --trace 'Type "Łódź" into the "Search docs" search box in Brave'
"$agent" --fixture brave 'Click "More" button on the page in Brave'
"$agent" --fixture brave 'Click "Documentation" link on the page in Brave'
"$agent" --fixture brave-stale 'Type "kbdcmd" into the search box in Brave'
```

The last simulation switches tabs after approval. Even though the new tab has the same URL, the result must be `stale_element` and the search box must stay empty.

For a **live search**, run `make agent-install` once, then check `~/bin/kbdcmd-agent --doctor` in your terminal. Choose one of these commands. The first uses the active HTTPS tab. If Brave is closed, has no windows or shows a recognized blank or new tab, it opens `https://search.brave.com/` first. The second explicitly opens Brave Search even when another site is active.

```sh
~/bin/kbdcmd-agent --planner apple --trace --auto-approve \
  'Inspect the page in Brave then type "kbdcmd" into the search box'
~/bin/kbdcmd-agent --trace 'Open Brave Search and fill its search box with "kbdcmd" without pressing Enter'
```

Without `--auto-approve`, opening the site and entering the text require separate approvals. The navigation uses the homepage URL alone. The agent rechecks the window, document, URL and field, sets the value once and reads it back. **It leaves the query in the box without pressing Enter.** A website can still send the text to its servers for suggestions. Use non-sensitive test text and remember that shell history can contain the command.

`Inspect page in Brave` alone stays read-only. When followed immediately by search input, inspection focuses on search fields so unrelated links do not exhaust the overview limit. A named box, a dialog, an unreadable page, or a site without a matching field never triggers navigation to a different site. Navigation and inspection both retain the document handle alongside its address. If another tab takes its place before input, even at the same address, the agent stops.

### Diagnose a page that opened but stayed empty

Run `~/bin/kbdcmd-agent --planner rules --trace 'Inspect page in Brave'` with the page selected. This reads controls without reopening the site. The trace events below leave out the address, labels and search text.

If `navigation focused_document` succeeded, the agent already verified the destination. Check the last `page` event to see how it looked for the field. With Brave Search still selected and the box empty, you can test just that step with `~/bin/kbdcmd-agent --planner rules --trace 'Type "kbdcmd" into the search box in Brave'`. Confirm the target at the prompt. A successful run ends with `Verified the text in the page search box. Enter was not pressed.`

| Trace after `[agent]` | What the agent observed |
| --- | --- |
| `navigation document_address` | A single outer web area reported the requested address. |
| `navigation focused_document` | The window scan was incomplete or missed the page. The focused control led back through the active document to the same window, and the document reported the requested address. |
| `navigation window_address` | One document was present in a complete scan. Only the window exposed the address. |
| `browser_background` or `window_unavailable` | Brave did not come forward or expose a regular window. Check for a dialog. |
| `document_missing`, `window_incomplete` or `window_unconfirmed` | The agent could not establish which document belonged to the selected window. |
| `address_missing` or `different_address` | The agent could not verify the destination. A window address cannot override a redirect. |
| `page search_field_missing` | Brave Search was identified but its search field had not appeared. |
| `page field_scan_incomplete` | The first scan and the browser’s field query could not establish a complete result. The agent can retry this read while the homepage loads. |
| `page native_field_query` | The browser supplied the fields directly. The agent still checks the approved field before writing and verifies its value afterward. |

When a search field scan is incomplete, the agent can ask [Chromium for the page’s controls](https://github.com/chromium/chromium/blob/main/ui/accessibility/platform/browser_accessibility_cocoa.mm#L2417-L2429) directly. It accepts up to 64 results and checks that every search field found by the original scan appears in that set. A changed document, conflicting results or ambiguous fields stop input. Focus alone cannot select a field. While the Brave Search homepage loads, the agent can retry the initial read up to four times within a one-second window. It never replays navigation, a click or a write to resolve an uncertain result.

| Goal | Request |
| --- | --- |
| Open an address after review | `Open https://search.brave.com/ in Brave` |
| Look up a site control without activating Brave | `Locate "Search docs" on the page in Brave` |
| Choose one of several differently named search boxes | `Type "kbdcmd" into the "Search docs" search box in Brave` |
| Press one enabled page button | `Click "More" button on the page in Brave` |
| Review and follow a link | `Click "Documentation" link on the page in Brave` |
| Inspect the browser’s native controls | `Inspect Brave Browser` |

Use the labels from the selected site. The overview lists up to 32 controls. An exact lookup checks the full scan before limiting the results. Only the outer page of one regular Brave window is supported. Nested frames, secure fields and the browser address bar are excluded. Search needs one empty, writable field with search semantics or a recognisable English or Polish search label. A site with custom controls or an incomplete Accessibility tree may be unavailable.

Each click requires a separate goal and asks for approval by default. The agent checks for a change to the button or verifies the exact HTTPS link destination, including path, query and fragment. If the site redirects or the result is uncertain, check Brave before trying again. The agent never automatically retries a press.

The adapter reads the [Chromium Accessibility tree](https://github.com/chromium/chromium/blob/main/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm#L2480-L2494) and uses the [field value setter](https://github.com/chromium/chromium/blob/main/ui/accessibility/platform/ax_platform_node_cocoa.mm#L2784-L2803). It requires no browser extension, remote debugging, JavaScript injection, clipboard access or Screen Recording.

## Fast iteration

| What changed | Run |
| --- | --- |
| [Planner prompt](prompts/planner.txt) | `"$agent" --planner apple --trace --dry-run "Bring Notes to the front for me"` |
| [Task planning prompt](prompts/task-plan.txt) | `"$agent" --planner apple --scenarios AgentDevelopment/scenarios/planning.json` |
| [Intent prompt](prompts/intent.txt) | `"$agent" --planner apple --scenarios AgentDevelopment/scenarios/variations.json` |
| [Outcome prompt](prompts/goal.txt) | `"$agent" --planner apple --scenarios AgentDevelopment/scenarios/outcomes.json` |
| [Section selection prompt](prompts/section.txt) | `"$agent" --planner apple --fixture folio --trace 'Enable ligatures in Aster Folio.'` |
| [Control selection prompt](prompts/controls.txt) | `"$agent" --planner apple --scenarios AgentDevelopment/scenarios/universal.json` |
| [Brave page prompt](prompts/page.txt) | `"$agent" --planner apple --fixture brave --trace 'Type "test" into the search box in Brave'` |
| [Next-step prompt](prompts/next-step.txt) | `"$agent" --planner apple --fixture textedit-button --trace "Show Find in TextEdit"` |
| [Fixtures](fixtures) or [scenarios](scenarios/tasks.json) | `"$agent" --scenarios AgentDevelopment/scenarios/tasks.json` |
| [AgentKit](../Sources/AgentKit) planning, policy or verification | `make agent-check` to compile, `make agent-test` to run the [Swift tests](../Tests/AgentTests) |
| [AgentMac](../Sources/AgentMac) or [AgentCLI](../Sources/AgentCLI) | `make agent` to refresh the executable or `make agent-smoke` to build and run the rules suite |
| All six suites with Apple Intelligence | `make agent-smoke-apple` to exercise the local model on simulated apps. Allow several minutes. |
| Signed install for live testing | `make agent-install` to refresh the binary and data snapshot |

Run `make agent` after any Swift change before testing the CLI directly. SwiftPM builds Core and its audio dependency on the first agent build, then reuses unchanged objects. AgentKit and its tests have no dependency on Core, AppKit or Foundation Models. The existing `kbdcmd` and `kbdcmd-app` targets have no agent dependency.

## Compare planners

```sh
"$agent" --scenarios AgentDevelopment/scenarios/tasks.json --planner rules --json
"$agent" --scenarios AgentDevelopment/scenarios/tasks.json --planner apple --json
"$agent" --planner apple --scenarios AgentDevelopment/scenarios/language.json
"$agent" --planner apple --scenarios AgentDevelopment/scenarios/variations.json
"$agent" --planner apple --scenarios AgentDevelopment/scenarios/outcomes.json
"$agent" --planner apple --prompt AgentDevelopment/prompts/planner.txt --trace --dry-run "Open Safari"
```

- **Auto** uses rules for exact commands and sequences. For other wording it can ask the local Apple model to propose a plan or classify a single goal. The [approval rules](#choose-when-to-confirm) are independent of planner selection.
- **Rules** runs without a language model. This is the default for scenario files.
- **Apple** uses Foundation Models on supported macOS 26+ systems with Apple Intelligence ready. It tests classification even on recognized commands and chooses steps for interactive goals. Invalid or incomplete input can stop before inference. A conflicting proposal cannot override a recognized command. There is no cloud fallback.

Swift binds the app and scope of each goal before inspecting the UI. When interpreting an outcome, the local model receives a masked request. Swift substitutes `<app>` for the named app and `<value1>` for a quoted literal. Unquoted phrases can reach the on-device model. Swift checks a proposed search term against the request and restores the original spelling. For exact controls, button presses and menu lookups, Swift keeps the literal label out of the classification request. Native third-party targets are represented to the model as a generic app. Explicit Brave website commands use a separate set of actions. The model sees the type of website request without the actual URL, control name or search text. Other requests can include their supplied text in the local classification pass. `--prompt` replaces the classification prompt only. Use English commands and the labels shown by the app.

For an ordinary step, the model gets the goal, app, observed facts, available actions and up to six recent steps. Section selection uses only the setting and candidate section names. The model sees facts such as `findHidden` and `findButton`. Native controls also carry completed goal types, the current constraint and short references such as `r5e1`. Each reference is valid only for that observation. The model can request a menu inspection, select one offered action or stop. A stale reference fails before a press. For a preference, the agent can include up to 12 filtered control labels and their roles, availability and state. A shorter view for the model never narrows the check for duplicate controls. The model has no access to raw Accessibility handles, window titles, field values, document text or row contents.

The runtime checks the original app, window and control again after approval. It verifies the result before continuing. For example, a menu press that reveals a search box leads to a fresh observation and separate review of the proposed text. A switch already in the requested state is verified without a press. The model cannot declare success or select an unrelated app or button. A dry run ends before inspecting the UI.

## Extend the simulations

Copy a JSON fixture into `fixtures/`. Use `--fixture NAME` for a built-in fixture or `--fixture path/to/file.json` for a local file. A missing or malformed fixture fails without falling through to live execution.

Each scenario gets a fresh workspace. Set `"fixture": "finder,textedit"` to share the foreground state of two simulated apps. Use distinct apps with at most one initially active. Scenario files resolve names from the sibling `fixtures/` directory. The runner compares the status and any supplied `route`, `steps` (ordered goal routes, including a failed attempt), `decisions`, `partial`, `items`, exact `note` or exact `document`. A TextEdit fixture can include an array of existing `documents`. Use `active`, `controls`, `findVisible`, `dialog`, `menus` and `disabledMenus` to vary the UI. Simulated approvals default to yes. Set `"approve": false` to test refusal.

For a third-party fixture supply `app` and `bundleIdentifier`. Use `afterPress` to specify the controls visible after the press. The scenario's `presses` array names the expected buttons in order and defaults to no presses. See [the player fixture](fixtures/player.json).

For native fields, set `value` and `writable`. A simulated `searchField` supports confirmation by default. Set `"confirmable": false` to disable it. An optional `searchButton` gives the zero-based index of a directly associated button. Set `"fault": "confirmationUncertain"` to simulate losing the reply to a submission. In a scenario, `type_search` counts a field write and `submit_search` counts a confirmation.

[Aster Folio](fixtures/folio.json) illustrates [outcome scenarios](scenarios/outcomes.json) for a new app. Give a `disclosure` a Boolean `selected` state and a `reveals` array of controls to expose after expansion. A control with `"appearsAfter": 1` becomes visible on the second control scan, which can simulate a change during approval.

Switches, radio buttons and rows have a Boolean `selected` state. Dropdowns use `options`, and a vertical scrollbar has a normalized `position` from 0 to 1. See [Harbor Desk](fixtures/harbor.json). Use `windowReadyAfter`, `controlsReadyAfter` or `incompleteScans` to delay discovery. The scenario's `controls` array checks the exact sequence of native actions, including a search reveal or picker press. Omitting it asserts no native control changes. [Native scenarios](scenarios/universal.json) work with either planner. [Language](scenarios/language.json) and [variations](scenarios/variations.json) exercise on-device interpretation.

For [Brave](fixtures/brave.json), `controls` describes the browser toolbar and `page.controls` describes the website. Use `afterPage` on a specific control or on the fixture to describe the result of a click. Explicit navigation needs an observable `page` or `afterPage` at the destination. The [focused page fixture](fixtures/brave-focused.json) hides the document from the window scan while keeping it reachable through focus. The [incomplete page fixture](fixtures/brave-incomplete.json) also marks the control scan as truncated. Its `pageAccess.fieldQuery` lists the zero-based control indices returned by the direct query. A scenario can assert the exact `searchText` or ordered `pageClicks`. Omitted expectations require no search input or website clicks.

```json
[
  {"id":"shopping", "fixture":"notes", "task":"Create a shopping list with tea and bread", "expected":"success", "route":"createNote", "note":"Shopping list\ntea\nbread"},
  {"id":"cancel", "fixture":"notes", "task":"Create a shopping list with tea", "approve":false, "expected":"denied"}
]
```

`--json` keeps machine-readable output on stdout. `--trace` goes to stderr and shows goal numbers, observations, available actions, selections and verification without UI labels or request text. Interactive approval prompts also use stderr and include the exact content. Scenario results include the ID, pass flag, failed checks, status, partial flag, calls and elapsed milliseconds. Compare `suggestion` (model classification or inferred plan) or `suggestions` (classifications for explicit clauses) with `route` (accepted command) and `decisions` (accepted choices, including steps that may later be declined or fail verification). A passing negative case means the agent refused or stopped as expected. Exit codes are 0 for success or a passing suite, 1 for a failed task or suite and 130 for cancellation. Argument errors use Swift Argument Parser's usage exit code.

## Test real apps

**Commands without `--fixture`, `--scenarios` or `--dry-run` can affect your Mac.** Start with `"$agent" "List apps"` to list running supported apps. `"$agent" "Open Calculator"` launches or focuses Calculator and checks it is in front. Neither command needs Accessibility access.

For protected operations, run `make agent-install`. This signs `~/bin/kbdcmd-agent` with identifier `org.libred.kbdcmd.agent` and copies the data snapshot to `~/bin/kbdcmd-agent-data/`. Set `AGENT_BIN_DIR` to change this directory. The installer uses an existing `kbdcmd-dev` identity when available, otherwise ad hoc signing. Set `SIGN_IDENTITY` to select a certificate or `KBDCMD_REQUIRE_CERT=1` to prevent ad hoc signing. An ad hoc rebuild may require granting access again.

Run `~/bin/kbdcmd-agent --doctor` from the terminal you plan to use. If required, review **System Settings → Privacy & Security → Accessibility** for the responsible terminal or signed agent. Keep direct grants off the debug binary. The agent never requests Screen Recording, resets permissions or installs a service.

For a live TextEdit test, check the text in the terminal prompt before typing `yes`. Anything else cancels before TextEdit opens. If you have an existing document, leave it open to check that only a new document receives the text.

```sh
~/bin/kbdcmd-agent --planner apple --trace "Open TextEdit and write Hello world"
```

| Live request | Preparation and expected result |
| --- | --- |
| `Inspect Notes` | Reports the activity, window type and exposed controls. Secure fields, text contents and web content are excluded. Try “What apps can I open?” for available system and third-party apps. |
| `Locate New Note in Notes` | Looks up the exact control name without pressing it. Works across the supported apps. |
| `Show sidebar in Finder` or `Hide sidebar in Finder` | Select a Finder window. The agent checks the enabled View command and changes visibility only if needed. The opposite command must appear afterward. |
| `Where is Find in TextEdit?` | Start TextEdit. The agent reports the matching menu paths without invoking them. |
| `Show Find in TextEdit` | Open a disposable document. The agent looks for the search field and invokes the enabled Find command only if needed. |
| `Open TextEdit and write Hello world` | Approve one new unsaved document. The agent uses **New** or **New Document**, checks for a unique new window with an empty editor, then verifies the text. It never saves the document. Use double quotes around the text if it could be mistaken for another instruction. |
| `List Finder folder` | Select a nonempty local folder in Finder. Only immediate item names exposed by Accessibility are returned, up to 100. This is a view of observed items, not a disk inventory. |
| `Create a note titled "Test" with body "Milk and eggs"` | Select an empty disposable folder directly under **On My Mac** in Notes. Show the sidebar and use List view. Review the folder and exact text before approving. The agent checks for one new row and an empty writable editor, then reads the text back. |
| `Open apple.com in Safari` | Review the full HTTPS URL before approving. Safari can verify an HTTPS homepage that redirects from `apple.com` to `www.apple.com`. Other changes to the host, path, query or fragment fail verification. |

You can omit `https://` when naming a domain in Safari or Brave. With `Open apple.com`, the agent checks for an exact app name or bundle ID first, then opens a recognized website in Safari. Use `Visit` or name the browser to make the destination explicit. Brave requires an exact address match before interacting with a page.

An app must expose the required native controls. Missing controls, unverified local folders, ambiguous targets and changed windows stop the task. In the default interactive mode, type `yes` to approve each prompt. Opening Notes to inspect its folder and creating a note require separate decisions if Notes is closed. Review the app before retrying any partial result, including after Ctrl-C. A write that timed out may still have taken effect.

Each request has a 48-call budget, a 120-second deadline and a 10-second budget per native step. Cancellation is cooperative around native calls. The agent never repeats a write after an uncertain result. The agent can change supported controls inside an app. Arbitrary scripts, clicks by coordinates, sending messages, deleting data and changes in System Settings are outside this command set. Use disposable content because command arguments may appear in shell history and previews contain the requested text.

## Local measurements

Measured on 15 December 2026 on an M1 Pro with 32 GB RAM, macOS 27.2.1 and Swift 6.4.2. The signed CLI installed in `~/bin` ran outside the checkout with simulated apps. The Apple planner used the real on-device model. Run `make agent-smoke` and `make agent-smoke-apple` to repeat the scenarios.

| Planner | Suite | Expected outcomes | Median per task | p95 |
| --- | --- | ---: | ---: | ---: |
| Rules | Existing tasks | 79/79 | <1 ms | 1 ms |
| Rules | Native controls | 31/31 | <1 ms | 2 ms |
| Apple | Existing tasks | 79/79 | 2.93 s | 21.68 s |
| Apple | Native controls | 31/31 | 2.98 s | 5.07 s |
| Apple | Inferred plans | 6/6 | 3.04 s | 5.81 s |
| Apple | Rephrased requests | 12/12 | 3.02 s | 5.15 s |
| Apple | Outcomes and follow-ups | 16/16 | 3.12 s | 6.03 s |
| Apple | More wording and context variations | 34/34 | 3.01 s | 6.11 s |

The table measures planning and simulation within a running process. The p95 is the nearest-rank 95th percentile. Rules completed 75 tasks and stopped as expected on 35. Apple completed 133 tasks and stopped as expected on 45. With Apple the median was 10 runtime calls and the maximum was 28.

Four of the existing tasks exceeded 20 seconds with `--planner apple`. These were an ambiguous Find bar in TextEdit (23.90 s), the Finder sidebar (22.55 s), a Brave page inspection and search fill (21.68 s), and showing Find after writing to a new document (32.84 s). An immediate four-case rerun passed in 15.60 s, 21.45 s, 4.14 s and 7.01 s respectively. The rules planner handled the same simulations in at most 1 ms each. Leave the planner on `auto` to skip model calls on exact commands.

The [Notes search case](scenarios/universal.json) took 3.73 s when explicitly using the Apple planner. With the default planner, 30 fresh launches of the installed CLI handled the same simulated request without invoking the model. Median time including process startup was **19.3 ms** and p95 was **23.5 ms**. Each run submitted the query exactly once. Another 30 launches across three fill-only layouts took 19.5 ms median and 23.8 ms p95. None submitted.

The nested section and switch follow-up (`compound-discovery`) used 28 runtime calls, including the observations, approvals and verification steps. That example exceeded the old 25-call limit. The current budget is 48 calls shared by the entire task.

Before the native controls work, the installed CLI handled 5 of the [12 rephrased requests](scenarios/language.json) with Apple on this Mac. The updated agent handled all 12. These examples were used during development and measure regression coverage. They do not predict success on arbitrary prompts.

All 188 isolated agent tests and 346 Core tests passed. The release executable also passed the 110 rules scenarios. A separate exercise used a new JSON-only video editor fixture with no edits to the prompts or Swift code. Nine tasks completed. The other three stopped as expected on denied approval, an unrelated category and a wrong section. The last case left the requested section open without changing a setting.

The native adapters passed 34 existing control cases, six disclosure and follow-up cases and 42 Brave cases using simulated Accessibility responses. A local check also connected the agent to an offscreen AppKit `NSSearchField` through a simulated Accessibility interface. The search target received one action for each explicit search and none for fill-only requests.

**Earlier live Notes search, confirmed 15 December 2026.** In a manual Terminal test with the default planner and `--auto-approve --trace`, the tester ran `Open Notes and put "quarterly report" in the search box, and search`. Notes displayed search results or a no-matches message. Either outcome confirms the search ran.

**Earlier live Brave Search check, confirmed 15 December 2026.** In a manual Terminal test with `--planner rules --auto-approve --trace`, an earlier build opened Brave Search and filled its search box with `kbdcmd` without submitting the query.
