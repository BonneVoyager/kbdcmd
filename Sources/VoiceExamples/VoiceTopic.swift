/// Shared by the spoken guide and Settings. Importing examples never links
/// the planner or computer controls into the menu bar app.
public enum VoiceTopic: String, CaseIterable, Sendable {
  case window, editing, search, file, transcript, telegram, notes, textEdit = "TextEdit", time, math, mac

  public var title: String {
    switch self {
    case .telegram: "Telegram"
    case .mac: "Mac and audio"
    case .notes: "Notes"
    case .textEdit: "TextEdit"
    case .window: "Windows"
    case .editing: "Selected text"
    case .search: "Search and websites"
    case .file: "Files"
    case .transcript: "Transcripts"
    case .time: "Time and dates"
    case .math: "Math and conversions"
    }
  }

  public var hint: String {
    switch self {
    case .telegram: "In Telegram for macOS, say “Show numbers” then “Choose number two”, or “Show grid” then “Zoom five”. Use “Approve action” for reviews. Sending takes two commands, “Send this draft” and “Confirm send”."
    case .mac: "Volume commands control the current sound output. They leave the microphone alone."
    case .notes: "For new notes, choose a local folder under On My Mac in Notes first."
    case .textEdit: "Dictated drafts open in a new, unsaved document."
    case .window: "Say an app’s name or keep the window you want in front."
    case .editing: "Select text in a supported native editor. Review each edit before it’s applied."
    case .search: "Web searches share the query with the search site. App searches use its search box."
    case .file: "Name a standard folder or open a folder in Finder first."
    case .transcript: "Search saved transcripts on this Mac by topic or date."
    case .time: "Use a city name for a time zone. Dates use your Mac’s calendar."
    case .math: "Ask for one calculation or a conversion between compatible units."
    }
  }

  public var examples: [String] {
    switch self {
    case .telegram:
      ["Show my unread chats on Telegram", "Search Telegram for Alex", "Open the Design chat in Telegram",
       "Next unread chat in Telegram", "Read the last three messages in Telegram", "Summarize this chat in Telegram",
       "Search this chat for Friday in Telegram", "Draft a reply in Telegram saying see you soon",
       "Open Saved Messages in Telegram", "Show numbers in Telegram",
       "Show actions for the last message in Telegram", "Show controls matching Settings in Telegram",
       "Pin the Design chat in Telegram", "Tell Zoe on Telegram that I am running late",
       "Show older messages in Telegram", "Show chat info in Telegram",
       "Open the first unread chat in Telegram", "Jump to the latest messages in Telegram",
       "Open Telegram settings, then Privacy and Security", "Search the Design chat for Friday in Telegram",
       "Next search result in Telegram", "Close chat search in Telegram", "Close the menu in Telegram"]
    case .mac:
      ["What’s my battery level?", "How many displays are connected?", "What’s my macOS version?",
       "What’s the volume?", "Turn the volume down", "Set volume to 30 percent", "Mute my Mac", "Unmute the speakers"]
    case .time:
      ["What time is it in San Francisco?", "What is 4 PM in London in Warsaw?",
       "What’s today’s date?", "What day is it three weeks from today?", "What time will it be in 45 minutes?"]
    case .math:
      ["What is 15 percent of 240?", "How much is 37 times 12?", "Convert 5 miles to kilometers",
       "How many minutes are in two hours?", "Convert minus ten Celsius to Fahrenheit", "What’s a 15 percent tip on 60 dollars?"]
    case .notes:
      ["Take a note that we need to order more coffee", "Make a shopping list with apples, milk and butter",
       "Create a note called Standup with the text We shipped the update", "Search Notes for project updates"]
    case .textEdit:
      ["Open a blank TextEdit document", "Open TextEdit and write Meeting agenda",
       "Show Find in TextEdit", "Put TextEdit on the right"]
    case .window:
      ["Put this window on the left", "Maximize this window", "Center this window",
       "Open Notes and TextEdit side by side", "Make this window bigger", "Move this window to the next display",
       "Minimize this window", "Restore the minimized TextEdit window", "Enter full screen", "Exit full screen"]
    case .editing:
      ["Make the selected text uppercase", "Convert the selection to title case",
       "Replace the selection with good morning", "Proofread the selection", "Shorten the selection",
       "Count the words in my selection", "Turn this into a bulleted list", "Sort the selected lines",
       "Make these lines a checklist", "Make the selection friendlier", "Use British spelling in my selection", "Summarize the selection",
       "Put my selection into a new note", "Summarize my selection in a new TextEdit document"]
    case .search:
      ["Search Notes for project updates", "Type coffee in the search box",
       "Search the web for hiking trails", "Open apple.com in Safari", "Open a new tab in Safari",
       "Search YouTube for Swift tutorials", "Search Wikipedia for Warsaw", "Find coffee shops on Google Maps"]
    case .file:
      ["Open my Downloads folder", "Count the PDFs in my Downloads folder",
       "List the PDFs in Finder then put the results in TextEdit", "Show the Finder sidebar",
       "Select the latest PDF in Downloads", "Find files containing invoice in Downloads", "Show me the last three files I downloaded"]
    case .transcript:
      ["Search my transcripts for project updates", "When did we mention launch dates yesterday?",
       "What did we say about shipping today?", "Show my last three meetings", "Show this week’s transcripts"]
    }
  }
}
