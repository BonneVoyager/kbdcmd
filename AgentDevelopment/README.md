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
"$agent" --fixture brave --trace 'Type "kbdcmd" into the search box in Brave'
"$agent" --fixture brave --planner apple --trace 'Type "Łódź" into the "Search docs" search box in Brave'
"$agent" --fixture brave 'Click "More" button on the page in Brave'
"$agent" --fixture brave 'Click "Documentation" link on the page in Brave'
"$agent" --fixture brave-stale 'Type "kbdcmd" into the search box in Brave'
```

The last simulation switches tabs after approval. Even though the new tab has the same URL, the result must be `stale_element` and the search box must stay empty.

For a **live search**, run `make agent-install` once, then check `~/bin/kbdcmd-agent --doctor` in your terminal. Select an HTTPS page with an empty search box in Brave and return to the terminal. The first command is read-only.

```sh
~/bin/kbdcmd-agent 'Inspect page in Brave'
~/bin/kbdcmd-agent 'Type "kbdcmd" into the search box in Brave'
```

Check the site, field name and exact text before typing `yes`. The agent rechecks the original window, document, URL and field. It sets the value once and reads it back. **It leaves the query in the box without pressing Enter.** A website can still send the text to its servers for suggestions. Use non-sensitive test text and remember that shell history can contain the command.

| Goal | Request |
| --- | --- |
| Open an address after review | `Open https://search.brave.com/ in Brave` |
| Look up a site control without activating Brave | `Locate "Search docs" on the page in Brave` |
| Choose one of several differently named search boxes | `Type "kbdcmd" into the "Search docs" search box in Brave` |
| Press one enabled page button | `Click "More" button on the page in Brave` |
| Review and follow a link | `Click "Documentation" link on the page in Brave` |
| Inspect the browser’s native controls | `Inspect Brave Browser` |

Use the labels from the selected site. The overview lists up to 32 controls. An exact lookup checks the full scan before limiting the results. Only the outer page of one regular Brave window is supported. Nested frames, secure fields and the browser address bar are excluded. Search needs one empty, writable field with search semantics or a recognisable English or Polish search label. A site with custom controls or an incomplete Accessibility tree may be unavailable.

Each click requires a separate request and approval. The agent checks for a change to the button or verifies the exact HTTPS link destination, including path, query and fragment. If the site redirects or the result is uncertain, check Brave before trying again. The agent never repeats the press.

The adapter reads the [Chromium Accessibility tree](https://github.com/chromium/chromium/blob/main/content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm#L2480-L2494) and uses the [field value setter](https://github.com/chromium/chromium/blob/main/ui/accessibility/platform/ax_platform_node_cocoa.mm#L2784-L2803). It requires no browser extension, remote debugging, JavaScript injection, clipboard access or Screen Recording.

## Fast iteration

| What changed | Run |
| --- | --- |
| [Planner prompt](prompts/planner.txt) | `"$agent" --planner apple --trace --dry-run "Bring Notes to the front for me"` |
| [Brave page prompt](prompts/page.txt) | `"$agent" --planner apple --fixture brave --trace 'Type "test" into the search box in Brave'` |
| [Next-step prompt](prompts/next-step.txt) | `"$agent" --planner apple --fixture textedit-button --trace "Show Find in TextEdit"` |
| [Fixtures](fixtures) or [scenarios](scenarios/tasks.json) | `"$agent" --scenarios AgentDevelopment/scenarios/tasks.json` |
| [AgentKit](../Sources/AgentKit) planning, policy or verification | `make agent-check` to compile, `make agent-test` to run the [Swift tests](../Tests/AgentTests) |
| [AgentMac](../Sources/AgentMac) or [AgentCLI](../Sources/AgentCLI) | `make agent` to refresh the executable or `make agent-smoke` to build and run the rules suite |
| Signed install for live testing | `make agent-install` to refresh the binary and data snapshot |

Run `make agent` after any Swift change before testing the CLI directly. SwiftPM builds Core and its audio dependency on the first agent build, then reuses unchanged objects. AgentKit and its tests have no dependency on Core, AppKit or Foundation Models. The existing `kbdcmd` and `kbdcmd-app` targets have no agent dependency.

## Compare planners

```sh
"$agent" --scenarios AgentDevelopment/scenarios/tasks.json --planner rules --json
"$agent" --scenarios AgentDevelopment/scenarios/tasks.json --planner apple --json
"$agent" --planner apple --prompt AgentDevelopment/prompts/planner.txt --trace --dry-run "Open Safari"
```

- **Auto** uses rules for exact commands. For other wording it can ask the local Apple model to classify a request and select steps. A free-form interpretation requires interactive review before a live action.
- **Rules** runs without a language model. This is the default for scenario files.
- **Apple** uses Foundation Models on supported macOS 26+ systems with Apple Intelligence ready. It tests classification even on recognized commands and chooses steps for interactive goals. Invalid or incomplete input can stop before inference. A conflicting proposal cannot override a recognized command. There is no cloud fallback.

Swift fixes the goal and target before inspecting the UI. For exact controls, button presses and menu lookups, Swift keeps the literal label out of the classification request. Native third-party targets are represented to the model as a generic app. Explicit Brave website commands use a separate set of actions. The model sees the type of website request without the actual URL, control name or search text. Other requests can include their supplied text in the local classification pass. `--prompt` replaces the classification prompt only. Use English commands and the labels shown by the app.

Each decision gets the goal, app, observed facts, available actions and up to six completed steps. The model sees facts such as `findHidden` and `findButton`. It never gets UI labels, field values, document contents or live Accessibility handles. The runtime validates each choice, rechecks the target and verifies the result. A premature `finish` fails. Only an explicit `Click` or `Press` request can authorize a generic button press. The model cannot select another app or button.

The loop handles app activation, control lookup, TextEdit Find, Finder sidebar visibility, Brave page interactions and creating content in Notes or TextEdit. An approved write keeps creation, insertion of the exact text and readback together. List, Inspect, menu lookup and HTTPS navigation use dedicated tools. A dry run ends before inspecting the UI.

## Extend the simulations

Copy a JSON fixture into `fixtures/`. Use `--fixture NAME` for a built-in fixture or `--fixture path/to/file.json` for a local file. A missing or malformed fixture fails without falling through to live execution.

Each scenario gets a fresh simulated app. Scenario files resolve fixtures from the sibling `fixtures/` directory. The runner compares the status and any supplied `route`, `decisions`, `partial`, `items`, exact `note` or exact `document`. A TextEdit fixture can include an array of existing `documents`. Use `active`, `controls`, `findVisible`, `dialog`, `menus` and `disabledMenus` to vary the UI. Simulated approvals default to yes. Set `"approve": false` to test refusal.

For a third-party fixture supply `app` and `bundleIdentifier`. Use `afterPress` to specify the controls visible after the press. The scenario's `presses` array names the expected buttons in order and defaults to no presses. See [the player fixture](fixtures/player.json).

For [Brave](fixtures/brave.json), `controls` describes the browser toolbar and `page.controls` describes the website. Use `afterPage` on a specific control or on the fixture to describe the result of a click. A scenario can assert the exact `searchText` or ordered `pageClicks`. Omitted expectations require no search input or website clicks.

```json
[
  {"id":"shopping", "fixture":"notes", "task":"Create a shopping list with tea and bread", "expected":"success", "route":"createNote", "note":"Shopping list\ntea\nbread"},
  {"id":"cancel", "fixture":"notes", "task":"Create a shopping list with tea", "approve":false, "expected":"denied"}
]
```

`--json` keeps machine-readable output on stdout. `--trace` goes to stderr and shows observations, available actions, selections and verification without UI labels or request text. Scenario results include the ID, pass flag, failed checks, status, partial flag, calls and elapsed milliseconds. Compare `suggestion` (model classification) with `route` (accepted command) and `decisions` (accepted choices, including steps that may later be declined or fail verification). A passing negative case means the agent refused or stopped as expected. Exit codes are 0 for success or a passing suite, 1 for a failed task or suite and 130 for cancellation. Argument errors use Swift Argument Parser's usage exit code.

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
| `Inspect Notes` | Reports the activity, window type and exposed controls. Secure fields, text contents and web content are excluded. Works with the ten supported system apps and installed third-party apps. |
| `Locate New Note in Notes` | Looks up the exact control name without pressing it. Works across the supported apps. |
| `Show sidebar in Finder` or `Hide sidebar in Finder` | Select a Finder window. The agent checks the enabled View command and changes visibility only if needed. The opposite command must appear afterward. |
| `Where is Find in TextEdit?` | Start TextEdit. The agent reports the matching menu paths without invoking them. |
| `Show Find in TextEdit` | Open a disposable document. The agent looks for the search field and invokes the enabled Find command only if needed. |
| `Open TextEdit and write Hello world` | Approve one new unsaved document. The agent uses **New** or **New Document**, checks for a unique new window with an empty editor, then verifies the text. It never saves the document. Use double quotes around the text if it could be mistaken for another instruction. |
| `List Finder folder` | Select a nonempty local folder in Finder. Only immediate item names exposed by Accessibility are returned, up to 100. This is a view of observed items, not a disk inventory. |
| `Create a note titled "Test" with body "Milk and eggs"` | Select an empty disposable folder directly under **On My Mac** in Notes. Show the sidebar and use List view. Review the folder and exact text before approving. The agent checks for one new row and an empty writable editor, then reads the text back. |
| `Open https://www.apple.com/ in Safari` | Review the full HTTPS URL before approving. This contacts the site. The agent checks the observed address and cannot verify a different destination after a redirect. |

An app must expose the required native controls. Missing controls, unverified local folders, ambiguous targets and changed windows stop the task. Approval requires typing `yes` in an interactive terminal. Opening Notes to inspect its folder and creating a note require separate decisions if Notes is closed. Review the app before retrying any partial result, including after Ctrl-C. A write that timed out may still have taken effect.

Each request has a 25-call budget, a 120-second deadline and a 10-second budget per native step. Cancellation is cooperative around native calls. The agent never repeats a write after an uncertain result. Arbitrary scripts, clicks by coordinates, sending messages, deleting data and changing settings are outside this command set. Use disposable content because command arguments may appear in shell history and previews contain the requested text.

## Local measurements

14 December 2026 on an M1 Pro with 32 GB RAM, macOS 27.2.1 and Swift 6.4.2. Signed development build on `feature/agent` starting from `24ab1b0`. Run the two scenario commands above with `/usr/bin/time -l` to repeat the measurements.

| Planner | Expected outcomes | Model calls | Median per task | p95 | Peak CLI RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| Rules | 60/60 | 0 | <1 ms | <1 ms | 16.0 MiB |
| Apple on device | 60/60 | 115 | 1,760 ms | 3,457 ms | 25.8 MiB |

Each run completed 37 simulated tasks and stopped as expected on 23 others, including six flagged as potentially partial. Both planners chose the same steps. Apple Intelligence made 57 classifications and 58 next-step decisions. Three invalid requests stopped before inference. The runtime counted 224 calls with rules and 282 with Apple, at most 11 and 15 per request respectively. The call budget includes next-step decisions and excludes initial classification. The timings cover planning and simulation. The memory figures cover the CLI process only. The runner does not collect token counts.

The 85 isolated agent tests and 346 Core tests passed. Interrupting the installed Apple planner during a simulated Brave search stopped it before text entry. The signed CLI passed the simulations from outside the checkout. Live Brave requests stopped with `permission_denied` before any action because the test process lacked Accessibility access. **Live page interaction, native inspection, menu and button actions, TextEdit and Notes editing, Safari navigation and disconnected inference still need verification.**
