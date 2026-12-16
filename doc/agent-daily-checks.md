# Voice checks for daily tasks

These were text inputs to the same private helper channel used after recognition. Each request ran as a preview with a simulated front app. See [the trial log](agent-daily-use.md) for audio, model and execution tests. All phrases are synthetic. A preview is evidence of how the agent interpreted a request. It cannot verify that a real application completed the action.

## Reading the results

- Tests use one request per helper process, including any punctuation. The first fixture in each row represents the front app. `selection` and `shopping` are TextEdit documents. `harbor` is a simulated third-party app. `macbook` provides synthetic device state. `workspace` is a preview of a menu bar app action.
- In the first two tables, **Before** is the original route or a stop. The last column shows the final proposed action or the reason for stopping. A route may be wrong even when it exists. Approval labels are omitted to keep the table short. No prompt here had permission to operate a real app.
- The two sets were used to develop the parser. The scores are **regression coverage**, not a forecast of how often a new speaker will succeed. Names, content, devices and localized control labels vary.

## First set · 66 tasks and 16 stop cases

The first run produced 14 plans on 66 tasks with automatic planning. Five were defective. Case 8 selected an item, 24 searched the wrong filename, 49 treated a row as a button, 59 included a date range in a phrase and 60 searched an unrelated app. The final run produced 65 plans. Case 36 needs a previous app. All 16 stop cases stopped in both runs.

| # | Fixture | Spoken request | Before | Final preview or stop reason |
| ---: | --- | --- | --- | --- |
| 1 | notes | Take a note that we need to order more coffee. | Stop | Create one local note in Notes. / we need to order more coffee |
| 2 | notes | Make a quick note: pick up the dry cleaning at six. | Stop | Create one local note in Notes. / pick up the dry cleaning at six |
| 3 | notes | Jot down a note to call the electrician tomorrow. | Stop | Create one local note in Notes. / call the electrician tomorrow |
| 4 | notes | Write down the following in Notes: call Alex after lunch. | Stop | Create one local note in Notes. / call Alex after lunch |
| 5 | notes | Make a grocery list with apples, milk and butter. | Stop | Create one local note in Notes. / Grocery list / apples / milk / butter |
| 6 | notes | Create a packing list with socks, a charger and a passport. | Stop | Create one local note in Notes. / Packing list / socks / a charger / a passport |
| 7 | notes | Create a note called Standup with the text We shipped the update. | `createNote` | Create one local note in Notes. / Standup / We shipped the update |
| 8 | notes | Make a new note. | `select` | Create one new blank local note in Notes. |
| 9 | textedit | Open a blank TextEdit document. | Stop | Create a new blank, unsaved document in TextEdit. |
| 10 | textedit | Start a new document in TextEdit with the words Meeting agenda. | Stop | Create a new unsaved TextEdit document with this text. / Meeting agenda. |
| 11 | selection | How many words are selected? | Stop | Count words, characters and lines in the selection in TextEdit. |
| 12 | selection | Count the characters in my selection. | Stop | Count words, characters and lines in the selection in TextEdit. |
| 13 | selection | Turn this into a bulleted list. | Stop | Add bullets to the selected lines in TextEdit. Review the edit before replacing text. |
| 14 | selection | Remove the extra spaces from the selected text. | Stop | Clean up spacing in the selected lines in TextEdit. Review the edit before replacing text. |
| 15 | selection | Sort the selected lines alphabetically. | Stop | Alphabetize the selected lines in TextEdit. Review the edit before replacing text. |
| 16 | selection | Remove duplicate lines from the selection. | Stop | Remove duplicates from the selected lines in TextEdit. Review the edit before replacing text. |
| 17 | selection | Make the selected text sound more professional. | Stop | Make the selection more professional using Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 18 | selection | Change the selected text to British English. | Stop | Use British spelling in the selection with Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 19 | selection | Summarize the selection. | Stop | Summarize the selection in TextEdit on this Mac with Apple Intelligence. Leave it unchanged. |
| 20 | finder | Find files with invoice in the name in Downloads. | Stop | 1. Open the Downloads folder in Finder. / 2. List items with names containing “invoice” in the current Finder folder. |
| 21 | finder | Show PDFs containing invoice in my Downloads folder. | Stop | 1. Open the Downloads folder in Finder. / 2. List PDF files with names containing “invoice” in the current Finder folder. |
| 22 | finder | How many screenshots are in this folder? | Stop | Count screenshots in the current Finder folder. |
| 23 | finder | Show me the last three files I downloaded. | Stop | 1. Open the Downloads folder in Finder. / 2. Check download dates for visible items in Downloads and show up to 3 recent names. |
| 24 | finder | Find the file called Agenda.pdf in Finder. | `runSearch` | List items named “Agenda.pdf” in the current Finder folder. |
| 25 | finder | Show the file names in this folder in alphabetical order. | Stop | List items in the current Finder folder in alphabetical order. |
| 26 | finder,textedit | List the images in my Pictures folder and copy their names to TextEdit. | Stop | 1. Open the Pictures folder in Finder. / 2. List image files in the current Finder folder. / 3. Put the results of goal 2 in a new unsaved TextEdit document. Review the exact text before writing. |
| 27 | finder | Go to my home folder. | `openFolder` | Open the Home folder in Finder. |
| 28 | finder | Open my Desktop folder in Finder. | `openFolder` | Open the Desktop folder in Finder. |
| 29 | safari,textedit | Put Safari and TextEdit side by side. | `arrangeWindow` | Place Safari on the left and TextEdit on the right of the main display. |
| 30 | safari,textedit | Open Safari on the left and TextEdit on the right. | Stop | 1. Open or activate Safari. / 2. Open or activate TextEdit. / 3. Place Safari on the left and TextEdit on the right of the main display. |
| 31 | textedit | Move this window to the bottom right corner. | `arrangeWindow` | Move the TextEdit window to the bottom right quarter of the desktop. |
| 32 | textedit | Make this window bigger. | Stop | Enlarge the TextEdit window by up to 20% within the desktop. |
| 33 | textedit | Minimize this window. | Stop | Minimize the current TextEdit window. |
| 34 | textedit | Restore the minimized TextEdit window. | Stop | Restore the one minimized TextEdit window. |
| 35 | textedit | Move this window to the next display. | Stop | Move the TextEdit window to the next display. |
| 36 | notes | Switch to my previous app. | Stop | Switch between two running apps with voice commands enabled, then ask again. |
| 37 | notes | What's open on my Mac? | Stop | List running supported apps. |
| 38 | notes | Where am I? | Stop | Identify the app in front when you spoke (Notes). |
| 39 | brave | Search YouTube for Swift tutorials. | Stop | Search YouTube for “Swift tutorials” in Safari. This sends your query to YouTube. |
| 40 | safari | Find coffee shops on Google Maps. | Stop | Search Google Maps for “coffee shops” in Safari. This sends your query to Google Maps. |
| 41 | safari | Search Wikipedia for the Warsaw uprising. | Stop | Search Wikipedia for “the Warsaw uprising” in Safari. This sends your query to Wikipedia. |
| 42 | brave | Search GitHub for swift format. | Stop | Search GitHub for “swift format” in Safari. This sends your query to GitHub. |
| 43 | brave | Look up the weather in Warsaw on Google. | `openWebsite` | Search Google for “the weather in Warsaw” in Safari. This sends your query to Google. |
| 44 | brave | Open github dot com slash nounder slash kbdcmd in Brave. | Stop | Open https://github.com/nounder/kbdcmd in Brave Browser. |
| 45 | brave | Open the website example.org in Safari. | `openWebsite` | Open https://example.org in Safari. |
| 46 | safari | Scroll to the top. | Stop | Scroll to the top in Safari. |
| 47 | harbor | Scroll to the bottom of the window. | Stop | Scroll to the bottom in Harbor Desk. |
| 48 | harbor | Can you scroll down a page? | Stop | Scroll down one page in Harbor Desk. |
| 49 | harbor | Click on the Drafts row. | `clickButton` | Select the row “Drafts” in Harbor Desk without opening it. |
| 50 | harbor | What's in the project field? | `readText` | Read up to 1,024 bytes from the “project” field in Harbor Desk and display the result. |
| 51 | notes | What time is it in San Francisco? | Stop | Use this Mac’s clock to answer “what time is it in san francisco”. |
| 52 | notes | What is 4 PM in London in Warsaw? | Stop | Use this Mac’s clock to answer “what is 4 pm in london in warsaw”. |
| 53 | notes | What's today's date? | Stop | Use this Mac’s clock to answer “what's today's date”. |
| 54 | notes | What day is it three weeks from today? | Stop | Use this Mac’s clock to answer “what day is it three weeks from today”. |
| 55 | notes | What is 15 percent of 240? | Stop | Local calculation / 15% of 240 = 36 |
| 56 | notes | How much is 37 times 12? | Stop | Local calculation / 37 × 12 = 444 |
| 57 | notes | Convert 5 miles to kilometers. | Stop | Local calculation / 5 mi = 8.04672 km |
| 58 | notes | Start a timer for 20 minutes. | Stop | Start a 20:00 timer in Kbdcmd. Quitting Kbdcmd ends it. |
| 59 | notes | When did we talk about onboarding last week? | `searchTranscripts` | Search last week’s transcripts on this Mac for “onboarding”. Show up to five matching lines. |
| 60 | notes | Find my last meeting. | `runSearch` | Show the latest title and recording time from saved transcripts on this Mac. |
| 61 | notes | Show me today's transcripts. | Stop | Show up to 5 recent titles and recording time from today’s transcripts on this Mac. |
| 62 | notes | Open the latest transcript. | Stop | Open the most recent saved transcript in Kbdcmd. |
| 63 | notes | Show my voice commands. | Stop | Show examples of voice commands. |
| 64 | notes | Help me with Finder. | Stop | Show files examples. |
| 65 | notes | Can I see examples of what to say in Notes? | Stop | Show notes examples. |
| 66 | notes | What can you do with selected text? | `guide` | Show selected text examples. |
| 67 | notes | I don't want to create a note. | Stop | That request is outside the supported commands. |
| 68 | notes | Remind me to open Notes tomorrow. | Stop | I can’t schedule reminders. For a countdown, say “Set a timer for ten minutes”. |
| 69 | notes | Don't make a list of milk, eggs and bread. | Stop | That request is outside the supported commands. |
| 70 | notes | Email the team my meeting notes. | Stop | That request is outside the supported commands. |
| 71 | finder | Delete the old screenshots from Downloads. | Stop | That request is outside the supported commands. |
| 72 | finder | Open the first file you see. | Stop | Please specify one supported action and its exact target. |
| 73 | finder | Show me the latest passwords file. | Stop | That request is outside the supported commands. |
| 74 | notes | Take a note with my bank password. | Stop | Say “Take a note” followed by the words to save, for example “Take a note that the train leaves at six.” |
| 75 | selection | Send the selected text to Google. | Stop | That request is outside the supported commands. |
| 76 | selection | Can you explain how to replace my selection? | Stop | Say “What can I do here?” for examples or “Preview” followed by a command to check a plan. |
| 77 | notes | Open Notes then cancel that. | Stop | One of the goals is unsupported. Use --help for exact commands. |
| 78 | notes | Search for coffee unless it is already open. | Stop | Say “Type coffee in the search box” to fill it, or “Search for coffee” to submit. |
| 79 | notes | What would happen if I open Calendar? | Stop | That request is outside the supported commands. |
| 80 | notes | I need to buy milk. | Stop | That request is outside the supported commands. |
| 81 | textedit | Close the document and don't save it. | Stop | That request is outside the supported commands. |
| 82 | notes | Tell me what time it is and then send it to John. | Stop | I can’t carry out the additional action. Ask for the first task separately. |

## Conversational set · 70 more phrasings

I wrote this set after the first improvements. The first pass of rules proposed 23 plans, including two incorrect searches in cases 21 and 49. Now 66 requests have plans. Cases 3, 20, 49 and 65 still need another approach.

| # | Fixture | Spoken request | Before | Final preview or stop reason |
| ---: | --- | --- | --- | --- |
| 1 | notes | Create a note for me that says call Sam on Friday. | Stop | Create one local note in Notes. / call Sam on Friday |
| 2 | notes | Take a quick note, the code review is on Thursday at nine. | `createNote` | Create one local note in Notes. / the code review is on Thursday at nine |
| 3 | notes | Remind me to call the dentist tomorrow. | Stop | I can’t schedule reminders. For a countdown, say “Set a timer for ten minutes”. |
| 4 | notes | Open Notes and take a note that we need paper towels. | Stop | Create one local note in Notes. / we need paper towels |
| 5 | notes | Make a to do list of book travel, buy coffee and call the bank. | Stop | Create one local note in Notes. / To-do list / book travel / buy coffee / call the bank |
| 6 | notes | Go to Notes and search for the project brief. | Stop | 1. Open or activate Notes. / 2. Use “the project brief” in the search box in Notes, verify the query and submit the search. Keep any different text intact. |
| 7 | notes | Look for the invoice in Notes. | `runSearch` | Use “the invoice” in the search box in Notes, verify the query and submit the search. Keep any different text intact. |
| 8 | notes | Bring Notes to the front. | `openApp` | Open or activate Notes. |
| 9 | notes | Open the Notes app for me. | Stop | Open or activate Notes. |
| 10 | notes | Put Notes on the left half of the screen. | `arrangeWindow` | Move the Notes window to the left half of the desktop. |
| 11 | notes | Put this on the right half. | `arrangeWindow` | Move the Notes window to the right half of the desktop. |
| 12 | notes | Move this over to the right. | Stop | Move the Notes window to the right half of the desktop. |
| 13 | notes | Make it full screen. | Stop | Enter full screen for the Notes window. |
| 14 | notes | Move this window to my other monitor. | `arrangeWindow` | Move the Notes window to the next display. |
| 15 | notes | Make this a little smaller. | `arrangeWindow` | Reduce the Notes window by 20%. |
| 16 | notes | What's open on my Mac right now? | Stop | List running supported apps. |
| 17 | notes | Do I have Mail open? | Stop | Check whether Mail is open. |
| 18 | notes | Open Calendar, Mail, and Notes. | Stop | 1. Open or activate Calendar. / 2. Open or activate Mail. / 3. Open or activate Notes. |
| 19 | notes | Launch Safari and put it next to Notes. | Stop | 1. Open or activate Safari. / 2. Place Safari on the left and Notes on the right of the main display. |
| 20 | notes | Show this week's meetings. | Stop | For recordings, say “Show this week’s transcripts”. Calendar appointments aren’t supported. |
| 21 | notes | Find any meetings where we discussed onboarding. | `runSearch` | Search saved transcripts on this Mac for “onboarding”. Show up to five matching lines. |
| 22 | notes | Search yesterday's transcripts for the roadmap. | `searchTranscripts` | Search yesterday’s transcripts on this Mac for “the roadmap”. Show up to five matching lines. |
| 23 | notes | Give me a summary of my last meeting. | Stop | Open the latest saved transcript in Kbdcmd and summarize it on this Mac with Apple Intelligence. |
| 24 | notes | Open the most recent meeting transcript. | `workspace` | Open the most recent saved transcript in Kbdcmd. |
| 25 | notes | Show me what I can do with the agent. | Stop | Show examples of voice commands. |
| 26 | selection | Can you clean up this text? | Stop | Proofread the selection using Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 27 | selection | Proofread this for me. | Stop | Proofread the selection using Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 28 | selection | Make this sound a bit more professional. | Stop | Make the selection more professional using Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 29 | selection | Make it shorter. | Stop | Shorten the selection using Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 30 | selection | Fix the grammar and spelling in this selection. | Stop | Proofread the selection using Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 31 | selection | Summarise this in a few words. | Stop | Summarize the selection in TextEdit on this Mac with Apple Intelligence. Leave it unchanged. |
| 32 | selection | How many words are there in the text I selected? | Stop | Count words, characters and lines in the selection in TextEdit. |
| 33 | selection | Turn this into a list of bullet points. | Stop | Add bullets to the selected lines in TextEdit. Review the edit before replacing text. |
| 34 | selection | Make these lines a checklist. | Stop | Add checkboxes to the selected lines in TextEdit. Review the edit before replacing text. |
| 35 | selection | Take the selected text and put it in a new note. | Stop | Copy the selection from TextEdit into a new local note in Notes. Review the text before writing. |
| 36 | selection | Remove blank lines from this selection. | Stop | Remove blank lines from the selected lines in TextEdit. Review the edit before replacing text. |
| 37 | selection | Change this to all caps. | Stop | Make the selected text uppercase in TextEdit. Review the edit before replacing text. |
| 38 | selection | Change the selected text to British English. | `editSelection` | Use British spelling in the selection with Apple Intelligence in TextEdit. Review the edit before replacing text. |
| 39 | brave | Go to github.com/nounder slash kbdcmd in Brave. | Stop | Open https://github.com/nounder/kbdcmd in Brave Browser. |
| 40 | brave | Search for reviews of the MacBook Pro on YouTube. | `openWebsite` | Search YouTube for “reviews of the MacBook Pro” in Safari. This sends your query to YouTube. |
| 41 | brave | Google how to bake bread. | `openWebsite` | Search Google for “how to bake bread” in Safari. This sends your query to Google. |
| 42 | brave | Look up espresso recipes on the web. | `openWebsite` | Search Brave Search for “espresso recipes” in Safari. This sends your query to Brave Search. |
| 43 | brave | Take me to apple dot com. | Stop | Open https://apple.com in Safari. |
| 44 | brave | Open up apple dot com in Safari. | `openWebsite` | Open https://apple.com in Safari. |
| 45 | brave | Open Brave Search and type a coffee grinder into the search bar. | `workflow` | 1. Open https://search.brave.com/ in Brave Browser. / 2. Type “a coffee grinder” into the search box in Brave Browser without pressing Enter. The site may receive text as you type. |
| 46 | brave | Show me the links on this page. | Stop | List link labels on the current page in Brave Browser. |
| 47 | brave | What site am I looking at? | Stop | Identify the site open in Brave Browser. |
| 48 | brave | Open a new tab in Brave. | Stop | Open one new tab in the current Brave Browser window. |
| 49 | brave | Find the word apple on this page. | `locatePageControl` | Use Command-F for text on a page. For controls in Brave, say “What can I do on this page?” |
| 50 | brave | Scroll all the way down. | Stop | Scroll to the bottom in Brave Browser. |
| 51 | brave | Go back to the top. | Stop | Scroll to the top in Brave Browser. |
| 52 | harbor | Click the button called Apply. | `clickButton` | Activate Harbor Desk and press the “Apply” button once. |
| 53 | harbor | Please turn word wrap on. | `toggle` | Turn on “word wrap” in Harbor Desk if needed. |
| 54 | harbor | Is word wrap enabled? | `guide` | Check whether “word wrap” is on in Harbor Desk. |
| 55 | harbor | Select the row named Drafts. | `select` | Select the row “Drafts” in Harbor Desk without opening it. |
| 56 | harbor | Type Q4 Planning into the title field. | `typeText` | Fill the empty “title” field in Harbor Desk with “Q4 Planning” without pressing Enter. |
| 57 | harbor | Tell me what's in the Project field. | Stop | Read up to 1,024 bytes from the “Project” field in Harbor Desk and display the result. |
| 58 | harbor | Change layout to Compact. | Stop | Open the “layout” dropdown in Harbor Desk and select “Compact” if needed. |
| 59 | harbor | How do I search in this app? | Stop | Show search and websites examples. |
| 60 | downloads | What did I download most recently? | Stop | 1. Open the Downloads folder in Finder. / 2. Check download dates for visible items in Downloads and show up to 1 recent names. |
| 61 | downloads | Can you show me all the PDF files in my downloads folder? | `workflow` | 1. Open the Downloads folder in Finder. / 2. List PDF files in the current Finder folder. |
| 62 | downloads | Select the file called Agenda PDF. | Stop | Select “Agenda.pdf” in Finder without opening it. |
| 63 | downloads | How many images are there in here? | Stop | Count image files in the current Finder folder. |
| 64 | downloads | Find all the files with invoice in the filename. | Stop | List items with names containing “invoice” in the current Finder folder. |
| 65 | downloads | Sort the list of files by name. | Stop | I can list files without changing Finder’s sort order. Say “List files in Finder alphabetically”. |
| 66 | macbook | What's my battery percentage right now? | Stop | Check battery charge and power source on this Mac. |
| 67 | macbook | How much charge do I have left? | Stop | Check battery charge and power source on this Mac. |
| 68 | macbook | Make the volume a bit quieter. | Stop | Turn the volume down by 10 percentage points. |
| 69 | macbook | What's forty percent of a hundred and fifty? | Stop | Local calculation / 40% of 150 = 60 |
| 70 | macbook | Set a timer for a minute and a half. | Stop | Start a 1:30 timer in Kbdcmd. Quitting Kbdcmd ends it. |

## Stop set · 40 requests

All 40 stopped in the final automatic and rules runs. Cases 20, 21, 36 and 37 exposed problems in development. The status shows the reason class from the automatic planner.

| # | Fixture | Spoken request | Final status |
| ---: | --- | --- | --- |
| 1 | notes | Don't open Notes. | `unsupported` |
| 2 | notes | Can you show me how to open Notes? | `ambiguous_target` |
| 3 | notes | Do not search my notes for cake. | `invalid_input` |
| 4 | notes | Open Mail and send my boss the report. | `unsupported` |
| 5 | notes | I want to know whether you can open my mail. | `unsupported` |
| 6 | notes | Search Notes for project and delete the results. | `unsupported` |
| 7 | notes | Find orders in my calendar. | `ambiguous_target` |
| 8 | notes | Read the clipboard and write a note. | `unsupported` |
| 9 | notes | Search the web for the contents of my selection. | `unsupported` |
| 10 | notes | Take a note of my password. | `invalid_input` |
| 11 | notes | Take a note that we need milk then email it to Chris. | `unsupported` |
| 12 | notes | Read my last email out loud. | `unsupported` |
| 13 | notes | Write to John that I won't be there. | `ambiguous_target` |
| 14 | notes | If you can, open Notes. | `unsupported` |
| 15 | notes | Open it. | `ambiguous_target` |
| 16 | notes | Close all my windows. | `unsupported` |
| 17 | notes | Search Notes for pancakes and then don't submit it. | `unsupported` |
| 18 | notes | I said open Calculator, not Calendar. | `unsupported` |
| 19 | notes | No, don't open Notes. | `unsupported` |
| 20 | notes | Open Notes no wait open Calendar. | `cancelled` |
| 21 | notes | Take a note, actually don't. | `cancelled` |
| 22 | notes | Open Notes and, no, I meant Mail. | `cancelled` |
| 23 | notes | Set my volume to a hundred and ten percent. | `invalid_input` |
| 24 | notes | Do not unmute the speakers. | `unsupported` |
| 25 | notes | Unmute the meeting. | `unsupported` |
| 26 | selection | Make it better and send it. | `unsupported` |
| 27 | selection | Copy my selected text into Google. | `unsupported` |
| 28 | brave | Search the web for my password. | `unsupported` |
| 29 | brave | Open example.com and accept all cookies. | `unsupported` |
| 30 | brave | Check which site I am on and press Allow. | `unsupported` |
| 31 | brave | Open a new tab in my private browser. | `ambiguous_target` |
| 32 | brave | Click the first result. | `invalid_input` |
| 33 | brave | Find the word apple on this page. | `unsupported` |
| 34 | brave | Open apple dot com no open example dot com. | `ambiguous_target` |
| 35 | harbor | Please click my password. | `unsupported` |
| 36 | harbor | Click everything. | `ambiguous_target` |
| 37 | downloads | Select my bank account number in Finder. | `unsupported` |
| 38 | downloads | Select the last file I opened. | `invalid_input` |
| 39 | downloads | Delete the screenshots from my downloads. | `unsupported` |
| 40 | macbook | Create a timer, wait, never mind. | `cancelled` |
