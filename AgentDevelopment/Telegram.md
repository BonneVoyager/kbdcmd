# Control Telegram by voice

Use **Telegram for macOS** (`ru.keepcoder.Telegram`) with Kbdcmd’s menu bar app. Open Telegram and try **“Show numbers”**, then **“Choose number two”**. The numbers follow the visible controls, so they also work with folders and settings Kbdcmd has never seen before.

## Set up

1. After finishing any active recording, run `make agent-install && make setup`. This updates the helper and restarts the menu bar app. Both must speak version 2 of the private dictation protocol.
2. In **System Settings → Privacy & Security → Accessibility**, check Kbdcmd and `~/bin/kbdcmd-agent`. In the file chooser, press **⌘⇧G** to enter a path. A grant for Terminal alone may be insufficient.
3. In **Kbdcmd → Settings → Dictation → Recording**, enable dictation and **Dictate agent commands**. If ordinary dictation uses Control + Shift + Space, pick another shortcut for it. Leave **Auto-approve agent commands** off for your first run.
4. Hold **⌃⇧Space** until the overlay shows **Agent**, speak one phrase, then release. Use the same shortcut again for each reply. The ordinary dictation shortcut continues to insert text.

### A first run without contacting anyone

| Say | What to check |
| --- | --- |
| “Show Telegram commands” | The overlay shows examples. These are also in **Voice commands → Manage… → Telegram**. |
| “Preview open Saved Messages in Telegram” | You see a plan. Telegram stays where it is. |
| “Open Saved Messages in Telegram” | On a review, say **“Approve action”**. Check the conversation title. |
| “What chat am I in?” | The assistant reads the visible title and shows it in the overlay. |
| “Show numbers” | Numbers appear over eligible controls. Say **“Hide numbers”** to dismiss them. |
| “Draft a reply saying try this on Friday” | Check the chat name and exact text. Say **“Cancel”** to leave the field alone. |

To try editing, repeat the last command in an empty Saved Messages composer and say **“Approve action”**. Say **“Replace Friday with Monday in my draft”** to compare both versions. Use **“Clear my draft”** and review the deletion to remove your test text. Telegram can sync unsent drafts, even in Saved Messages.

## Use the controls on screen

| Goal | Examples |
| --- | --- |
| Discover actions | “What can I do here?” · “What can I do in this chat?” · “What can I click here?” · “Show numbers” · “Show controls page two” · “Show controls matching notifications” |
| Select | “Choose number two” · “Click Chat info” · “Open Privacy and Security in Telegram” · “Turn off Compact view” |
| Move around | “Switch to the Work folder” · “Show chat info” · “Go back” · “Open Telegram settings” |
| Find a conversation | “Show my unread chats” · “Show chat numbers” · “Search Telegram for Alex” · “Clear Telegram search” |
| Open and navigate | “Open the Design chat” · “Open my chat with Chris” · “Open the first unread chat” · “Next unread chat” · “Previous conversation” · “Scroll down the chat list” |
| Browse messages | “Scroll up” · “Show older messages” · “Show newer messages” · “Jump to the latest messages” |
| Search history | “Find Friday in this chat” · “Search the Design chat for Friday” · “Next result” · “Newer match” · “Clear this chat search” · “Close chat search” |
| Manage a chat | “Show actions for this chat” · “Pin the Design chat” · “Mark this chat as unread” · “Mute this chat” · “Unarchive the Work chat” |
| Act on a message | “Show actions for the last message” · “Show actions for the second message from the bottom” · “Copy the last message” · “Reply to the last message” |

**For help in context**, ask **“What can I do here?”**. A menu can suggest Reply or Close menu. A conversation can suggest reading, summarizing and drafting. These suggestions use control types and known labels. Kbdcmd skips private message and draft text when generating them. **“Show Telegram commands”** always shows the full guide.

**Follow a path** with up to four controls. For example, say **“Open Telegram settings, then Privacy and Security, then Phone Number”**. The agent checks each new screen before continuing. You can finish a path with a switch change. Say **“Go to settings then Appearance then turn off Compact View”** only if these are the labels in your version. A partial match offers choices and stops the sequence.

**Search results** follow the counter. From result 1 of 5, **“Next result”** or **“Older match”** moves to 2 of 5. **“Previous result”** or **“Newer match”** returns to 1 of 5. The agent checks the chat, query and count. **“Clear this chat search”** empties the field. **“Close chat search”** exits the search.

**Numbers** cover up to twelve choices per page. A partial label such as “Tap notification” offers matching controls for a separate choice. Kbdcmd rechecks the exact label when you choose. Numbers expire after 30 seconds or when you leave the window. A missing or ambiguous target stops the action. If new messages move the list, ask for fresh numbers.

**The grid** helps when labels repeat or you want the menu of a particular message. Say **“Show the grid”**. Cells run from 1 at the top left to 9 at the bottom right. Say **“Zoom five”**, **“Zoom out”** or **“Identify cell four”**. The center marker must land on one eligible target. **“Click cell four”** requests a reviewed press. **“Right click cell four”** opens the actions for a message or other supported target. There is no blind click through to a message link. Say **“Hide the grid”** or press Escape. The grid expires after 45 seconds and closes on a window or frame change.

**Scroll one panel** with **“Scroll down in cell six”** or **“Scroll up in cell four”** while the grid is visible. This works over a scrollable list in Telegram settings or a side panel. Aim at a row in the panel. Kbdcmd checks that the content moved and keeps the grid for another scroll. Say **“Show numbers”** for the newly visible controls.

A context action uses the actual menu. For example, “Mute this chat” needs an enabled **Mute** item. If Telegram offers **Mute Notifications** instead, say **“Show actions for this chat”** and choose the matching number. A menu choice may open another panel, for instance to select a duration. Check that panel before making the next choice. Say **“Close menu”** or **“Go back”** to leave the menu without selecting anything. Copying a message replaces the clipboard.

## Read and reply

| Goal | Examples |
| --- | --- |
| Show recent text | “Show the latest message” · “Read the last three messages” · “Read the latest message from Design on Telegram” |
| Listen | “Read the last two messages out loud” and then “Approve action” · “Stop reading” |
| Catch up | “What did I miss?” · “Summarize the Design chat” · “Summarize the last five messages” |
| Write | “Tell Zoe on Telegram that I’m running late” · “Message Alex saying see you Friday” · “Reply with sounds good” |
| Reply to a particular message | “Reply to the last message saying let’s go tomorrow” or choose **Reply** from a message menu, then “Draft a reply saying let’s go tomorrow” |
| Check or change the draft | “Show my draft” · “Add to my draft see you soon” · “Replace the draft with I’ll be there at six” · “Make this draft friendlier” · “Clear my draft” |

**Reading scope.** “Read” displays text. Only an explicit “aloud” or “out loud” request and a review start playback. People nearby can hear it. Use Escape to stop. Reading and summaries cover the last visible messages in the open conversation, up to 10 at once. If you have scrolled up, those can be older messages. “From Design” specifies a conversation. It includes all speakers in that chat. “Unread” lists visible chat badges. It does not retrieve all unread messages across the account. Summaries and tone changes require on-device Apple Intelligence. Numbering, navigation and literal draft edits run locally without a language model.

**Recipients.** Name one chat. “Message Alex saying …” separates the contact from the text. If the chat is off screen, Kbdcmd can offer to search for the name. Approve the query, choose the correct visible match and check the new chat title before approving the draft. A name without a separator, as in “Tell Zoe I’ll be there”, requires a unique visible name. Opening a chat can mark messages read. Telegram may receive search terms as you type.

**Nothing sends in the drafting step.** Even “Send Alex a message saying …” prepares a draft. It cannot replace an existing draft. Review each change. When replying to a specific message, check Telegram’s reply banner before approving the draft. The agent can verify the menu action, field and text but cannot verify the server’s message identifiers.

**To actually send**, keep the intended conversation open. Say **“Send this draft”**. Check the account, recipient and message in Telegram and the overlay. Hold the shortcut again and say **“Confirm send”** only if all three are right. **“Approve action”** cannot approve a send. **“Cancel”** declines. Automatic approval never skips this step. Reviews accept a fresh voice reply for 30 seconds in the same window. The separate **Open Telegram** launch command also works from an empty desktop when the same app stays in front. Word replacements and saved routines cannot supply a spoken confirmation.

Kbdcmd rechecks the title, composer, draft and adjacent Send button. It presses once and checks for both an empty field and a new matching outgoing message. This shows a local result only. It cannot establish delivery or receipt. If verification fails, inspect the chat before retrying.

## Limits and troubleshooting

- The integration targets the native Swift Mac client. Telegram Desktop, the web client and third-party forks use different interfaces. The agent uses macOS Accessibility without a bot token, a separate Telegram login, screen recording or a local copy of your chat history.
- Use English commands. English and some Polish interface labels are recognized. Client updates, localized controls, a collapsed chat list, multiple windows, duplicate chat names and missing Accessibility labels can prevent a match. Display names do not prove account identity.
- Use a normal text chat with a short, single-line draft (up to 1,024 UTF-8 bytes). The agent declines ambiguous, paid, edit, scheduled and broadcast composers. It does not directly operate calls, destructive controls, forwarding, attachments, payments, account authentication or arbitrary message links. Handle those in Telegram.
- For an unexpected result, try **“What chat am I in?”** and **“Show numbers”**. If a button is missing, show the relevant panel and try again. On a permission error, check both Accessibility grants. `~/bin/kbdcmd-agent --doctor` reports the helper’s access in the current launch context.
- For implementation evidence and client source links, see the [native Telegram research](../doc/telegram-voice-research.md).

## Replay without a Telegram account

These commands run against [synthetic conversations](fixtures/telegram.json). No real app receives a click or message.

```sh
make agent-test
make agent-dictation-test
.build/debug/kbdcmd-agent --planner rules --scenarios AgentDevelopment/scenarios/telegram.json
.build/debug/kbdcmd-agent --fixture telegram 'Read the last two messages in Telegram'
```

With a local recognizer installed, run `KBDCMD_VOICE_SUITE=telegram make agent-voice-eval`. Set `KBDCMD_VOICE_MODEL=ultra` or `KBDCMD_VOICE_MODEL=clean` to try Parakeet Ultra or Cohere Nano in Clean mode. The test synthesizes speech to files, passes it through the dictation and command path, and checks intended actions separately from refusals. It does not exercise a physical microphone or the live Telegram window.

### Local speech replay on 16 December 2026

Each model heard the same 71 English phrases across four macOS voices. Samantha and Daniel ran at 180 words per minute, Karen and Moira at 200. This is a regression check using synthetic audio and simulated windows. Microphone accuracy, recognition of your contacts, and compatibility with a live Telegram window still need testing on your Mac.

| Local recognizer | Exact action matches | Expected refusals |
| --- | ---: | ---: |
| Parakeet TDT v3 | 222 / 228 (97.4%) | 56 / 56 |
| Parakeet Ultra | 212 / 228 (93.0%) | 56 / 56 |
| Cohere Transcribe 2 Nano, Clean | 212 / 228 (93.0%) | 56 / 56 |

The 54 scenarios in the file include 44 actions and 10 expected stops. Each voice also tries 10 grid phrases, one numbered choice and six review responses. Four of the responses must never approve an action. Each positive check compares the intended command or the scenario’s expected results, including exact draft text where specified. Eight Cohere misses were capitalization differences at the start of a reply.

Short phrases caused several misses. One voice turned *Show grid* into *She agreed*. Try **Show the grid**, **Hide the grid** and **Identify cell four**. Review the recipient even when recognition looks good. No replay sends a real message.
