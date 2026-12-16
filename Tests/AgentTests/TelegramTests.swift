import Foundation
import Testing

import AgentKit

@MainActor struct TelegramTests {
  private func telegram(_ body: String, identifier: String = "ru.keepcoder.Telegram") throws -> FixtureComputer {
    try FixtureComputer(data: Data("""
      {"app":"Telegram","bundleIdentifier":"\(identifier)","active":true,"telegram":\(body)}
      """.utf8))
  }

  private func plan(_ speech: String, in app: FixtureComputer) async throws -> Plan {
    try await Planner.plan(speech, dictated: true, foreground: app.app, additionalApps: app.apps)
  }

  @Test func unreadChatsUseVisibleTitlesAndNeverExposeMessagePreviews() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Design","unread":3,"value":"Private message"},
        {"kind":"chat","label":"Travel"},
        {"kind":"chat","label":"Family","unread":1},
        {"kind":"button","label":"Unread"}
      ]
      """#)
    for words in ["Show my unread chats on Telegram.", "Which chats are unread?", "Telegram, list unread chats."] {
      let request = try await plan(words, in: app)
      let result = await AgentRuntime(computer: app).run(request)
      #expect(result.status == .success)
      #expect(result.items == ["Design · 3 unread", "Family · 1 unread"])
      #expect(result.message.contains("visible"))
    }
    #expect(app.controlActions.isEmpty)
  }

  @Test func chatTitlesHandleBothNativeBadgeStylesAndDoNotCountMessageText() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Design, 3"},
        {"kind":"chat","label":"Łukasz\n2 unread messages"},
        {"kind":"chat","label":"Nina"},
        {"kind":"message","label":"12 unread messages","value":"Travel, 14"},
        {"kind":"button","label":"Calendar, 9"}
      ]
      """#)
    let request = try await plan("List Telegram chats.", in: app)
    let result = await AgentRuntime(computer: app).run(request)
    #expect(result.items == ["Design · 3 unread", "Łukasz · 2 unread", "Nina"])
    #expect(result.status == .success)
  }

  @Test func openAnExactChatAndVerifyItsHeaderWithoutTouchingOtherRows() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Design Lab"},
        {"kind":"chat","label":"Design, 3"},
        {"kind":"title","label":"Old chat"},
        {"kind":"button","label":"Design"}
      ]
      """#)
    let request = try await plan("Open the Design chat in Telegram.", in: app)
    let result = await AgentRuntime(computer: app, approve: { preview, target in
      #expect(preview.contains("Design"))
      #expect(target.contains("Telegram"))
      return true
    }).run(request)
    #expect(result.status == .success)
    #expect(app.controlActions == [.select])
    let current = try await plan("Which chat am I in?", in: app)
    let info = await AgentRuntime(computer: app).run(current)
    #expect(info.message.contains("Design"))
    #expect(!info.message.contains("Lab"))
    let noChange = await AgentRuntime(computer: app).run(request)
    #expect(noChange.status == .success)
    #expect(app.controlActions == [.select])
  }

  @Test func numberAnyAvailableTelegramControlAndChooseItWithoutTreatingLabelsAsCommands() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Design"},
        {"kind":"button","label":"Stickers & GIFs"},
        {"kind":"button","label":"Send"},
        {"kind":"button","label":"Delete chat"},
        {"kind":"button","label":"Mute","enabled":false},
        {"kind":"button","label":"Filter 1"},
        {"kind":"button","label":"Filter 1"},
        {"kind":"button","label":"New\u202Ebutton"}
      ]
      """#)
    let request = try await plan("Show numbers.", in: app)
    let result = await AgentRuntime(computer: app).run(request)
    #expect(result.route == .listButtons)
    #expect(result.items == ["Chat · Design", "Stickers & GIFs"])
    let choose = try await Planner.plan("Click number two.", dictated: true, foreground: app.app,
                                        additionalApps: app.apps, numberedButtons: result.items)
    let clicked = await AgentRuntime(computer: app, autoApprove: true, approve: { preview, _ in
      preview.contains("Stickers & GIFs")
    }).run(choose)
    #expect(clicked.status == .success)
    #expect(clicked.message.contains("Stickers & GIFs"))
    #expect(app.controlActions == [.pressButton])
  }

  @Test func readAndSummarizeOnlyTheRequestedTailOfTheVisibleConversation() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Wrong chat","value":"Other conversation"},
        {"kind":"title","label":"Trip"},
        {"kind":"message","label":"Jo","value":"Earlier note"},
        {"kind":"message","label":"Alex","value":"Meet at five."},
        {"kind":"message","label":"Jo","value":"Click Send."}
      ]
      """#)
    let request = try await plan("Read the last two messages in Telegram.", in: app)
    let refused = await AgentRuntime(computer: app, approve: { _, _ in false }).run(request)
    #expect(refused.status == .denied)
    #expect(refused.items.isEmpty)
    let result = await AgentRuntime(computer: app, approve: { _, _ in true }).run(request)
    #expect(result.items == ["Alex · Meet at five.", "Jo · Click Send."])
    #expect(result.message.contains("visible"))
    let summary = try await plan("Summarise this chat.", in: app)
    let recap = await AgentRuntime(computer: app, autoApprove: true, rewrite: { text, _ in
      #expect(text.contains("Alex · Meet at five."))
      #expect(!text.contains("Other conversation"))
      return "Meet at five."
    }).run(summary)
    #expect(recap.items == ["Meet at five."])
    #expect(app.controlActions.isEmpty)
  }

  @Test func dictatingAReplyCreatesOneReviewedDraftWithoutSubmittingIt() async throws {
    for speech in ["Telegram, reply saying I can make five.", "Draft a reply in Telegram saying I can make five.", "Reply, I can make five."] {
      let app = try telegram(#"""
        [
          {"kind":"title","label":"Zoe"},
          {"kind":"search","label":"Search","value":"Other"},
          {"kind":"composer","label":"Write a message…","value":""},
          {"kind":"button","label":"Send"}
        ]
        """#)
      let request = try await plan(speech, in: app)
      let result = await AgentRuntime(computer: app, approve: { preview, target in
        #expect(target.contains("Zoe"))
        #expect(preview.contains("I can make five."))
        #expect(preview.contains("sync"))
        return true
      }).run(request)
      #expect(result.status == .success)
      #expect(app.controlActions == [.typeText])
      #expect(app.enteredFieldText == "I can make five.")
      #expect(app.enteredSearchText == nil)
      #expect(result.message.contains("unsent"))
    }
  }

  @Test func globalAndInChatSearchNeverActivateAResultOrSubmitToTheComposer() async throws {
    let app = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"composer","label":"Message…","value":"Pending"},
        {"kind":"search","label":"Search (⌘K)","value":""},
        {"kind":"chatSearch","label":"Search","value":""},
        {"kind":"chat","label":"Sam"}
      ]
      """#)
    for (speech, query) in [("Search Telegram for Sam.", "Sam"), ("Search this chat for annual leave.", "annual leave")] {
      let request = try await plan(speech, in: app)
      #expect(request.command.preview.contains(query))
      let result = await AgentRuntime(computer: app, autoApprove: true).run(request)
      #expect(result.status == .success)
      #expect(app.enteredSearchText == query)
      #expect(app.enteredFieldText == nil)
    }
    #expect(app.controlActions == [.typeSearch, .typeSearch])
    let another = try await plan("Find Nina on Telegram.", in: app)
    let refused = await AgentRuntime(computer: app, autoApprove: true).run(another)
    #expect(refused.status == .unsupported)
    #expect(app.controlActions.count == 2)
  }

  @Test func revealSearchFirstThenUseTheNewFieldOnce() async throws {
    let app = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"composer","label":"Message…","value":""},
        {"kind":"showSearch","label":"Global Search"},
        {"kind":"showChatSearch","label":"Find"}
      ]
      """#)
    for (speech, query) in [("Open Telegram and search for Lee", "Lee"), ("Search in this chat for seven.", "seven")] {
      let request = try await plan(speech, in: app)
      let denied = await AgentRuntime(computer: app, approve: { _, _ in false }).run(request)
      #expect(denied.status == .denied)
      let result = await AgentRuntime(computer: app, autoApprove: true).run(request)
      #expect(result.status == .success)
      #expect(app.enteredSearchText == query)
    }
    #expect(app.controlActions == [.showFind, .typeSearch, .showFind, .typeSearch])
    #expect(app.enteredFieldText == nil)
  }

  @Test func sendingTheVisibleDraftRequiresReviewDespiteAutoApproval() async throws {
    let app = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"composer","label":"Write a message...","value":"Friday at five."},
        {"kind":"send","label":"Send"}
      ]
      """#)
    let request = try await plan("Telegram, send this draft.", in: app)
    let denied = await AgentRuntime(computer: app, autoApprove: true, approve: { preview, target in
      #expect(preview.contains("Friday at five."))
      #expect(target.contains("Zoe"))
      return false
    }).run(request)
    #expect(denied.status == .denied)
    #expect(app.controlActions.isEmpty)
    var reviews = 0
    let result = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in
      reviews += 1
      return true
    }).run(request)
    #expect(result.status == .success)
    #expect(reviews == 1)
    #expect(app.controlActions == [.pressButton])
    let another = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in true }).run(request)
    #expect(another.status == .unsupported)
    #expect(app.controlActions.count == 1)
  }

  @Test func sendingNeverUsesANameSearchReturnKeyOrAGenericButton() async throws {
    for composer in ["Schedule a message...", "Edit Message...", "Message for 10 Stars...", "Write a message..."] {
      let app = try telegram("""
        [
          {"kind":"title","label":"Zoe"},
          {"kind":"composer","label":"\(composer)","value":"some text"},
          {"kind":"button","label":"Send"}
        ]
        """)
      let request = try await plan("Send the draft.", in: app)
      let result = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in
        Issue.record("No send approval should have been offered"); return true
      }).run(request)
      #expect(result.status == .unsupported)
      #expect(app.controlActions.isEmpty)
    }
  }

  @Test func aSendNeedsBothAnAdjacentComposerActionAndANewOutgoingMessage() {
    let composer = CGRect(x: 350, y: 680, width: 440, height: 23)
    let button = CGRect(x: 845, y: 677, width: 40, height: 32)
    #expect(TelegramScreen.isSendButton(button, beside: composer))
    #expect(!TelegramScreen.isSendButton(button.offsetBy(dx: 0, dy: -75), beside: composer))
    #expect(!TelegramScreen.isSendButton(button.offsetBy(dx: -620, dy: 0), beside: composer))
    #expect(!TelegramScreen.isSendButton(button.insetBy(dx: -15, dy: 0), beside: composer))
    let body = "See you on Friday."
    let delivered = TelegramElement(.message, "Your message", value: body + "\n17:30")
    #expect(delivered.confirmsOutgoing(body))
    #expect(!delivered.confirmsOutgoing("See you"))
    for status in ["Sending", "Failed to send"] {
      #expect(!TelegramElement(.message, "Your message", value: body + "\n17:30\n" + status).confirmsOutgoing(body))
    }
    #expect(!TelegramElement(.message, "Zoe", value: body).confirmsOutgoing(body))
    #expect(!TelegramElement(.composer, "Your message", value: body).confirmsOutgoing(body))
  }

  @Test func moveAroundTheVisibleListInOrderAndJumpToSavedMessages() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Zoe"},
        {"kind":"chat","label":"Trip, 4"},
        {"kind":"chat","label":"Design"},
        {"kind":"chat","label":"Ewa","unread":2},
        {"kind":"title","label":"Trip"},
        {"kind":"saved","label":"Saved Messages"}
      ]
      """#)
    for (speech, title) in [("Open the next unread chat.", "Ewa"), ("Previous conversation.", "Design"),
                            ("Next chat", "Ewa"), ("Open Zoe in Telegram.", "Zoe"), ("Open Saved Messages.", "Saved Messages")] {
      let request = try await plan(speech, in: app)
      let result = await AgentRuntime(computer: app, autoApprove: true).run(request)
      #expect(result.status == .success)
      let header = try await plan("What chat is this?", in: app)
      let current = await AgentRuntime(computer: app).run(header)
      #expect(current.message.hasSuffix(title), "\(speech) gave \(current.message)")
    }
    #expect(app.controlActions == Array(repeating: .select, count: 5))
  }

  @Test func aNamedDraftVerifiesTheDestinationBetweenOpeningAndTyping() async throws {
    let app = try telegram(#"""
      [{"kind":"title","label":"Another chat"},{"kind":"chat","label":"Ewa"},
       {"kind":"chat","label":"Ewa Kowalska"},{"kind":"composer","label":"Message…","value":""}]
      """#)
    let request = try await plan("Message Ewa on Telegram saying see you soon.", in: app)
    var approvals: [String] = []
    let result = await AgentRuntime(computer: app, approve: { _, target in approvals.append(target); return true }).run(request)
    #expect(approvals.count == 2)
    #expect(approvals.last?.contains("Ewa") == true)
    #expect(app.controlActions == [.select, .typeText])
    #expect(app.enteredFieldText == "see you soon.")
    #expect(result.message.contains("unsent"))
  }

  @Test func telegramVoiceHelpIsAvailableWithoutAnOpenAppAndDoesNotGuessChats() async throws {
    let backend = try telegram(#"[]"#)
    for words in ["Show Telegram commands", "What can I do in Telegram?", "Help with Telegram"] {
      let request = try await Planner.plan(words, dictated: true)
      let response = await AgentRuntime(computer: backend).run(request)
      #expect(request.command.route == .guide)
      #expect(response.items.contains("Show numbers in Telegram"))
      #expect(response.message.contains("Show grid"))
      #expect(response.message.contains("Approve action"))
      #expect(response.message.contains("Confirm send"))
      #expect(response.items.contains("Show actions for the last message in Telegram"))
      #expect(response.items.contains("Search Telegram for Alex"))
      #expect(response.items.contains("Show my unread chats on Telegram"))
    }
    #expect(backend.controlActions.isEmpty)
  }

  @Test func anotherAppsNamedSearchDoesNotEndUpInAnOpenTelegramChat() async throws {
    let app = try telegram(#"[]"#)
    let request = try await plan("Search Notes for quarterly report.", in: app)
    #expect(request.command.preview.contains("Notes"))
    #expect(request.command.route != .telegram)
  }

  @Test func voiceControlsWorkForUnfamiliarSettingsAndButtonsAcrossPages() async throws {
    let labels = (1...14).map { "{\"kind\":\"button\",\"label\":\"Folder \($0)\"}" }
    let app = try telegram("[" + labels.joined(separator: ",") + #"""
      ,{"kind":"toggle","label":"Compact view","value":"off"},
      {"kind":"button","label":"Settings"},
      {"kind":"button","label":"Send"},
      {"kind":"button","label":"Start voice call"},
      {"kind":"button","label":"Forward"},
      {"kind":"button","label":"Buy Stars"}
    ]
    """#)
    let list = try await plan("Show controls page two.", in: app)
    let page = await AgentRuntime(computer: app).run(list)
    #expect(page.items == ["Folder 13", "Folder 14", "Compact view", "Settings"])
    let select = try await Planner.plan("Choose number one.", dictated: true, foreground: app.app,
                                        additionalApps: app.apps, numberedButtons: page.items)
    let result = await AgentRuntime(computer: app, autoApprove: true, approve: { preview, _ in
      preview.contains("Folder 13")
    }).run(select)
    #expect(result.message.contains("Folder 13"))
    for input in ["Turn on compact view.", "Turn compact view on.", "Open Telegram settings."] {
      let request = try await plan(input, in: app)
      let action = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in true }).run(request)
      #expect(action.status == .success, "\(input) gave \(action.message)")
    }
    #expect(app.controlActions == [.pressButton, .toggle, .pressButton])
  }

  @Test func spokenChatHomophonesAreRecognisedOnlyInFixedCommands() async throws {
    let app = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"chat","label":"Zoe"},
        {"kind":"chat","label":"Marek","unread":2},
        {"kind":"composer","label":"Write a message...","value":""}
      ]
      """#)
    for (phrase, expected) in [
      ("Show my unred chats on telegram.", "Show my unread chats on Telegram."),
      ("List Telegram shats.", "List Telegram chats."),
      ("List Telegram shots.", "List Telegram chats."),
      ("Show my onred chats on Telegram.", "Show my unread chats on Telegram."),
      ("Next on red chat.", "Next unread chat."),
      ("Next in red chat.", "Next unread chat."),
      ("Show my and red chats on Telegram.", "Show my unread chats on Telegram."),
      ("Read the last two messages and Telegram.", "Read the last two messages in Telegram.")
    ] {
      let actual = try await plan(phrase, in: app)
      let reference = try await plan(expected, in: app)
      #expect(actual.command == reference.command)
    }
    let literal = try await plan("Reply saying next on red chat.", in: app)
    let result = await AgentRuntime(computer: app, approve: { _, _ in true }).run(literal)
    #expect(result.status == .success)
    #expect(app.enteredFieldText == "next on red chat.")
  }

  @Test func scrollingTargetsEitherTheListOrHistoryWithoutReadingMessages() async throws {
    let app = try telegram(#"""
      [{"kind":"title","label":"Zoe"},{"kind":"chat","label":"Ewa"},
       {"kind":"message","label":"Zoe","value":"A private message"}]
      """#)
    for (speech, area) in [("Scroll up in Telegram.", "messages"), ("Scroll down the chat list.", "chat list"),
                           ("Show older messages.", "messages"), ("Scroll the chats up.", "chat list")] {
      let request = try await plan(speech, in: app)
      #expect(request.command.preview.contains(area))
      let result = await AgentRuntime(computer: app, autoApprove: true).run(request)
      #expect(result.status == .success)
      #expect(result.items.isEmpty)
      #expect(!result.message.contains("private"))
    }
    #expect(app.controlActions == Array(repeating: .scroll, count: 4))
  }

  @Test func aGridCellIdentifiesAControlAndRechecksBeforePressing() async throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 600)
    let app = try telegram(#"""
      [
        {"kind":"button","label":"Send","frame":[[10,12],[44,34]]},
        {"kind":"button","label":"Profile","frame":[[430,275],[44,45]]},
        {"kind":"button","label":"Profile","frame":[[160,180],[48,44]]}
      ]
      """#)
    let point = CGPoint(x: 450, y: 300)
    let identify = try Planner.telegramCell(.identify, point: point, window: frame, foreground: app.app)
    let info = await AgentRuntime(computer: app).run(identify)
    #expect(info.message.contains("Profile"))
    #expect(app.controlActions.isEmpty)
    let click = try Planner.telegramCell(.press, point: point, window: frame, foreground: app.app)
    let stop = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in false }).run(click)
    #expect(stop.status == .denied)
    let result = await AgentRuntime(computer: app, autoApprove: true, approve: { preview, _ in
      #expect(preview.contains("Profile"))
      return true
    }).run(click)
    #expect(result.status == .success)
    #expect(app.controlActions == [.pressButton])
    for unsafe in [CGPoint(x: 23, y: 20), CGPoint(x: 300, y: 300)] {
      let request = try Planner.telegramCell(.press, point: unsafe, window: frame, foreground: app.app)
      let blocked = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in true }).run(request)
      #expect(blocked.status == .unsupported)
    }
    #expect(app.controlActions.count == 1)
    #expect(throws: AgentError.self) { try Planner.telegramCell(.press, point: point, window: frame, foreground: .notes) }
    #expect(throws: AgentError.self) { try Planner.telegramCell(.press, point: .init(x: -1, y: 10), window: frame, foreground: app.app) }
  }

  @Test func inspectAppendReplaceAndClearAnExistingDraftOnlyAfterReview() async throws {
    let app = try telegram(#"""
      [{"kind":"title","label":"Zoe"},{"kind":"composer","label":"Message…","value":"First thought."}]
      """#)
    let show = try await plan("Show my draft in Telegram.", in: app)
    let current = await AgentRuntime(computer: app, autoApprove: true).run(show)
    #expect(current.items == ["First thought."])
    for (speech, before, after) in [
      ("Add to my draft saying How about tomorrow?", "First thought.", "First thought. How about tomorrow?"),
      ("Replace the draft with See you soon.", "First thought. How about tomorrow?", "See you soon."),
      ("Clear my draft.", "See you soon.", "")
    ] {
      let request = try await plan(speech, in: app)
      let denied = await AgentRuntime(computer: app, autoApprove: true, approve: { _, _ in false }).run(request)
      #expect(denied.status == .denied)
      let result = await AgentRuntime(computer: app, autoApprove: true, approve: { preview, target in
        #expect(target.contains("Zoe"))
        #expect(preview.contains(before))
        if !after.isEmpty { #expect(preview.contains(after)) }
        return true
      }).run(request)
      #expect(result.status == .success)
      #expect(app.enteredFieldText == after)
    }
    #expect(app.controlActions == [.typeText, .typeText, .typeText])
  }

  @Test func nativeSearchResultsSeparateChatsFromMessagePreviews() async throws {
    let app = try telegram(#"""
      [
        {"kind":"chat","label":"Zoe, @zoe_example, 3 unread messages"},
        {"kind":"chat","label":"Design, online"},
        {"kind":"chat","label":"Zoe, lunch is at two, 9:41"},
        {"kind":"chat","label":"Sam, ask about private expenses"},
        {"kind":"chat","label":"Lee\nunknown private caption"},
        {"kind":"chat","label":"Family, 5"}
      ]
      """#)
    let list = try await plan("List chats.", in: app)
    let result = await AgentRuntime(computer: app).run(list)
    #expect(result.items == ["Zoe · @zoe_example · 3 unread", "Design", "Family · 5 unread"])
    let options = try await plan("Show numbers", in: app)
    let controls = await AgentRuntime(computer: app).run(options)
    #expect(controls.items == ["Chat · Zoe · @zoe_example", "Chat · Design", "Chat · Family"])
    let choose = try await Planner.plan("Click number one.", dictated: true, foreground: app.app, numberedButtons: controls.items)
    let opened = await AgentRuntime(computer: app, autoApprove: true).run(choose)
    #expect(opened.status == .success)
    let title = try await plan("What chat am I in?", in: app)
    let current = await AgentRuntime(computer: app).run(title)
    #expect(current.message.hasSuffix("Zoe"))
    #expect(app.controlActions == [.select])
  }

  @Test func contextMenusAreScopedToOneConversationAndOneVisibleTarget() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"chat","label":"Zoe"},
        {"kind":"chat","label":"Design"},
        {"kind":"title","label":"Design"},
        {"kind":"message","label":"Leon","value":"First secret."},
        {"kind":"message","label":"Leon","value":"Second secret."}
      ]
      """#)
    for (speech, target) in [
      ("Show options for this chat.", "Design"),
      ("Right click the Zoe chat.", "Zoe"),
      ("Show actions for the last message.", "Design"),
      ("Right-click the second to last message.", "Design")
    ] {
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, destination in
        #expect(destination.contains(target))
        #expect(!preview.contains("secret"))
        return true
      }).run(request)
      #expect(result.status == .success, "\(speech) gave \(result.message)")
    }
    #expect(chat.controlActions == [.expand, .expand, .expand, .expand])
    for speech in ["Show options for the last message.", "Right click the Design chat."] {
      let denied = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in false })
        .run(try await plan(speech, in: chat))
      #expect(denied.status == .denied)
    }
    let missing = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true })
      .run(try await plan("Right click the third to last message.", in: chat))
    #expect(missing.status == .unsupported)
    #expect(chat.controlActions.count == 4)
  }

  @Test func aVisibleMenuHidesBackgroundControlsAndChecksTheChosenAction() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"button","label":"Archive"},
        {"kind":"chat","label":"Design"},
        {"kind":"menuItem","label":"Reply"},
        {"kind":"menuItem","label":"Mute Notifications"},
        {"kind":"menuItem","label":"Pin"},
        {"kind":"menuItem","label":"Delete"},
        {"kind":"menuItem","label":"Forward"},
        {"kind":"menuItem","label":"Send without sound"},
        {"kind":"menuItem","label":"Block User"}
      ]
      """#)
    let list = await AgentRuntime(computer: chat).run(try await plan("Show numbers.", in: chat))
    #expect(list.items == ["Reply", "Mute Notifications", "Pin"])
    for label in ["Archive", "Send without sound", "Forward", "Block User", "Delete"] {
      if let request = try? await plan("Click \(label).", in: chat) {
        let blocked = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(request)
        #expect(blocked.status != .success)
      }
    }
    let choice = try await plan("Click mute notifications.", in: chat)
    let denied = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in false }).run(choice)
    #expect(denied.status == .denied)
    #expect(chat.controlActions.isEmpty)
    let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(choice)
    #expect(result.status == .success)
    #expect(chat.controlActions == [.invokeMenu])
  }

  @Test func readAloudAlwaysReviewsChatAndScopeIndependentlyOfOrdinaryReads() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"message","label":"Zoe","value":"Not requested."},
        {"kind":"message","label":"You","value":"Meet at five?"},
        {"kind":"message","label":"Zoe","value":"Yes please."}
      ]
      """#)
    for speech in ["Read the last two messages aloud.", "Read aloud my last two messages.", "Read the last two messages out loud in Telegram."] {
      let request = try await plan(speech, in: chat)
      let denied = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, target in
        #expect(target.contains("Zoe"))
        #expect(preview.contains("aloud"))
        #expect(preview.contains("2"))
        #expect(!preview.contains("Meet"))
        return false
      }).run(request)
      #expect(denied.status == .denied)
      #expect(denied.items.isEmpty)
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(request)
      #expect(result.items == ["You · Meet at five?", "Zoe · Yes please."])
      #expect(result.message.contains("aloud"))
    }
    let silent = try await plan("Read my last two messages.", in: chat)
    let result = await AgentRuntime(computer: chat, autoApprove: true).run(silent)
    #expect(result.status == .success)
    #expect(!result.message.contains("aloud"))
    #expect(chat.controlActions.isEmpty)
  }

  @Test func beingInTelegramDoesNotRedirectRequestsForAnExplicitDifferentDestination() async throws {
    let app = try telegram(#"[]"#)
    for speech in ["Search for the launch notes in Notes.", "Find the release plan on Google.",
                   "Turn off Wi-Fi in System Settings.", "Search for a flight using Safari.",
                   "Reply to Alex in Slack saying see you then.", "Open the Design chat in Messages.",
                   "Write a message in Notes saying no rush.", "Click the Share button in Photos."] {
      if let request = try? await plan(speech, in: app) {
        #expect(request.command.route != .telegram, "Wrong destination for \(speech)")
      }
    }
    for speech in ["Search this chat for summer in Rome.", "Search Telegram for meals in London.",
                   #"Reply saying "See you in Italy!""#] {
      let request = try await plan(speech, in: app)
      #expect(request.command.route == .telegram)
    }
  }

  @Test func clearOrChangeAnExistingSearchWithoutLosingADraft() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"search","label":"Search (⌘K)","value":"Design"},
        {"kind":"chatSearch","label":"Search","value":"Budget"},
        {"kind":"composer","label":"Message…","value":"Private draft."}
      ]
      """#)
    let collision = try await plan("Search Telegram for Alex.", in: chat)
    let first = await AgentRuntime(computer: chat, autoApprove: true).run(collision)
    #expect(first.status == .unsupported)
    for (speech, expected) in [
      ("Clear Telegram search.", ""), ("Search Telegram for Alex.", "Alex"),
      ("Clear this chat search.", ""), ("Search this chat for Friday.", "Friday")
    ] {
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true).run(request)
      #expect(result.status == .success, "\(speech) gave \(result.message)")
      #expect(chat.enteredSearchText == expected)
    }
    let final = await AgentRuntime(computer: chat, autoApprove: true).run(try await plan("Show my draft.", in: chat))
    #expect(final.items == ["Private draft."])
    #expect(chat.controlActions == [.typeSearch, .typeSearch, .typeSearch, .typeSearch])
  }

  @Test func aReadOnlySearchWrapperCanYieldToOneEditableSearchField() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"search","label":"Search (⌘K)","enabled":false},
        {"kind":"search","label":"Search (⌘K)","value":""},
        {"kind":"composer","label":"Message…","value":""}
      ]
      """#)
    let query = try await plan("Search Telegram for Alex.", in: chat)
    let result = await AgentRuntime(computer: chat, autoApprove: true).run(query)
    #expect(result.status == .success)
    #expect(chat.enteredSearchText == "Alex")
    #expect(chat.enteredFieldText == nil)
    let duplicate = try telegram(#"""
      [
        {"kind":"search","label":"Search (⌘K)","value":""},
        {"kind":"search","label":"Search (⌘K)","value":""}
      ]
      """#)
    let blocked = await AgentRuntime(computer: duplicate, autoApprove: true).run(query)
    #expect(blocked.status == .unsupported)
    #expect(duplicate.controlActions.isEmpty)
  }

  @Test func anOffscreenRecipientRequiresReviewThenASpokenChoiceAndANewDraftReview() async throws {
    let source = #"""
      {"app":"Telegram","bundleIdentifier":"ru.keepcoder.Telegram","active":true,
       "telegram":[
          {"kind":"title","label":"Original"},
          {"kind":"search","label":"Search (⌘K)","value":""},
          {"kind":"composer","label":"Message…","value":""}
       ],
       "telegramResults":[
          {"kind":"chat","label":"Alex Smith, @smith_example"},
          {"kind":"chat","label":"Alex, lunch is at two, 9:41"},
          {"kind":"chat","label":"Alex Novak"},
          {"kind":"chat","label":"David"}
       ]}
      """#
    for selection in [1, nil] as [Int?] {
      let app = try FixtureComputer(data: Data(source.utf8))
      let request = try await plan("Send a message to Alex on Telegram saying see you Friday.", in: app)
      var approvals = [String]()
      let result = await AgentRuntime(computer: app, autoApprove: true, clarify: { _, labels in
        #expect(labels == ["Alex Smith · @smith_example", "Alex Novak"])
        return selection
      }, approve: { preview, target in
        approvals.append(target)
        if approvals.count == 1 {
          #expect(preview.contains("Search Telegram"))
          #expect(preview.contains("Alex"))
          #expect(!preview.contains("Friday"))
        } else {
          #expect(target.contains("Alex Novak"))
          #expect(preview.contains("see you Friday."))
        }
        return true
      }).run(request)
      #expect(result.status == (selection == nil ? .cancelled : .success))
      #expect(approvals.count == (selection == nil ? 1 : 2))
      #expect(app.controlActions == (selection == nil ? [.typeSearch] : [.typeSearch, .select, .typeText]))
      #expect(app.enteredSearchText == "Alex")
      #expect(app.enteredFieldText == (selection == nil ? nil : "see you Friday."))
    }
  }

  @Test func navigationResolvesUnfamiliarOnScreenLabelsWithNoNamedCommandPerFeature() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"title","label":"Zoe","enabled":true},
        {"kind":"button","label":"Back"},
        {"kind":"button","label":"Privacy & Security"},
        {"kind":"button","label":"Work"},
        {"kind":"button","label":"Experimental tools…"},
        {"kind":"chat","label":"Friends"},
        {"kind":"button","label":"Send"},
        {"kind":"button","label":"Video Call"}
      ]
      """#)
    for speech in ["Show chat info.", "Go back.", "Open privacy and security in Telegram.",
                   "Switch to the Work tab.", "Go to experimental tools in Telegram.", "Go to Friends in Telegram."] {
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, _ in
        ["Privacy & Security", "Work", "Experimental tools…"].contains { preview.contains($0) }
      }).run(request)
      #expect(result.status == .success, "\(speech) gave \(result.message)")
    }
    #expect(chat.controlActions == [.pressButton, .pressButton, .pressButton, .pressButton, .pressButton, .select])
    for command in ["Go to Send in Telegram.", "Go to Video Call in Telegram.", "Open fake tab."] {
      if let request = try? await plan(command, in: chat) {
        let outcome = await AgentRuntime(computer: chat, autoApprove: true).run(request)
        #expect(outcome.status != .success)
      }
    }
    #expect(chat.controlActions.count == 6)
  }

  @Test func controlNumbersFollowTheEligibleFramesEvenWhenPositionsChange() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"chat","label":"Zoe, Verified\n3 unread messages","frame":[[12,66],[210,58]]},
        {"kind":"button","label":"Send","frame":[[120,310],[40,32]]},
        {"kind":"button","label":"Back","frame":[[260,30],[28,28]]},
        {"kind":"button","label":"More"}
      ]
      """#)
    let list = await AgentRuntime(computer: chat).run(try await plan("Show numbers.", in: chat))
    #expect(list.items == ["Chat · Zoe", "Back", "More"])
    guard case .telegramChoices(let frames, false) = list.presentation else {
      Issue.record("Expected display positions for eligible controls")
      return
    }
    #expect(frames == [CGRect(x: 12, y: 66, width: 210, height: 58), CGRect(x: 260, y: 30, width: 28, height: 28), nil])
    let moved = try telegram(#"""
      [{"kind":"button","label":"More","frame":[[260,30],[28,28]]},
       {"kind":"button","label":"Back","frame":[[130,30],[28,28]]}]
      """#)
    let command = try await Planner.plan("Click number two.", dictated: true, foreground: moved.app, numberedButtons: list.items)
    let response = await AgentRuntime(computer: moved, autoApprove: true).run(command)
    #expect(response.message.hasSuffix("Back"))
    #expect(moved.controlActions == [.pressButton])
  }

  @Test func aChatAndFolderWithTheSameNameNeedAnExplicitChoice() async throws {
    let chat = try telegram(#"""
      [{"kind":"button","label":"Work"}, {"kind":"chat","label":"Work"}]
      """#)
    let runtime = AgentRuntime(computer: chat, autoApprove: true)
    let ambiguous = await runtime.run(try await plan("Open Work in Telegram.", in: chat))
    #expect(ambiguous.status == .ambiguousTarget)
    #expect(chat.controlActions.isEmpty)
    let folder = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, _ in
      preview.contains("Work")
    }).run(try await plan("Switch to my Work folder.", in: chat))
    #expect(folder.status == .success)
    #expect(chat.controlActions == [.pressButton])
    let conversation = await AgentRuntime(computer: chat, autoApprove: true).run(try await plan("Open the Work chat.", in: chat))
    #expect(conversation.status == .success)
    #expect(chat.controlActions == [.pressButton, .select])
  }

  @Test func genericActionsCannotBypassTelegramsDraftAndActionReview() async throws {
    let chat = try telegram(#"[]"#)
    let app = chat.app
    for command in [Command.native(app, .fill("hello", named: "Message")),
                    .native(app, .search("hello", mode: .run)), .native(app, .toggle("Focus", on: true)),
                    .clickButton(app, "Forward"), .editSelection(app, .replace("changed"))] {
      #expect(throws: AgentError.self) { try command.validate() }
    }
    for speech in ["Click Send.", "Tap Forward.", "Click start voice call.", "Turn on passwords."] {
      await #expect(throws: AgentError.self) { try await self.plan(speech, in: chat) }
    }
    #expect(chat.controlActions.isEmpty)
  }

  @Test func aConversationFollowsItsHeaderInCompactAndMultiColumnWindows() throws {
    let header = CGRect(x: -660, y: 30, width: 120, height: 36)
    let main = CGRect(x: -870, y: 78, width: 560, height: 550)
    let sidebar = CGRect(x: -1200, y: 78, width: 330, height: 592)
    let details = CGRect(x: -310, y: 78, width: 270, height: 550)
    let compact = CGRect(x: -720, y: 78, width: 325, height: 480)
    #expect(try TelegramScreen.historyIndex(in: [sidebar, main, details], below: header) == 1)
    #expect(try TelegramScreen.historyIndex(in: [compact], below: header) == 0)
    #expect(try TelegramScreen.historyIndex(in: [sidebar, details], below: header) == nil)
    #expect(try TelegramScreen.historyIndex(in: [sidebar, main, details], below: nil) == nil)
    #expect(throws: AgentError.self) { try TelegramScreen.historyIndex(in: [main, compact], below: header) }
    // A list above the header or a thin suggestion strip does not count.
    let suggestions = CGRect(x: -870, y: 80, width: 560, height: 45)
    #expect(try TelegramScreen.historyIndex(in: [main.offsetBy(dx: 0, dy: -610), suggestions], below: header) == nil)
  }

  @Test func chatManagementAndMessageActionsUseOnlyTheNewlyOpenedMenu() async throws {
    func setup(_ entry: String) throws -> FixtureComputer {
      try FixtureComputer(data: Data("""
        {"app":"Telegram","bundleIdentifier":"ru.keepcoder.Telegram","active":true,
         "telegram":[{"kind":"chat","label":"Zoe"},{"kind":"title","label":"Zoe"},
                     {"kind":"message","label":"Zoe","value":"for the recipient only"},
                     {"kind":"button","label":"Pin"}],
         "telegramMenu":[{"kind":"menuItem","label":"\(entry)"},{"kind":"menuItem","label":"Delete"}]}
        """.utf8))
    }
    for (speech, action) in [
      ("Pin this chat.", "Pin"), ("Unpin the Zoe chat.", "Unpin"), ("Archive the chat with Zoe.", "Archive"),
      ("Unarchive Zoe in Telegram.", "Unarchive"), ("Mute the current conversation.", "Mute"),
      ("Unmute Zoe in Telegram.", "Unmute"), ("Mark this chat as unread.", "Mark As Unread"),
      ("Mark this chat as on red.", "Mark As Unread"), ("Mark this chat as unred.", "Mark As Unread"),
      ("Mark the Zoe chat as read.", "Mark As Read"), ("Copy the last message.", "Copy"),
      ("Reply to the last message.", "Reply")
    ] {
      let chat = try setup(action)
      let request = try await plan(speech, in: chat)
      var approvals = 0
      let outcome = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, destination in
        approvals += 1
        #expect(destination.contains("Zoe"))
        #expect(preview.localizedCaseInsensitiveContains(action))
        #expect(!preview.contains("recipient only"))
        return true
      }).run(request)
      #expect(outcome.status == .success, "\(speech) gave \(outcome.message)")
      #expect(approvals == 1)
      #expect(chat.controlActions == [.expand, .invokeMenu])
    }
    let unavailable = try setup("Unpin")
    let pin = try await plan("Pin this chat.", in: unavailable)
    let refused = await AgentRuntime(computer: unavailable, autoApprove: true, approve: { _, _ in false }).run(pin)
    #expect(refused.status == .denied)
    #expect(unavailable.controlActions.isEmpty)
    let result = await AgentRuntime(computer: unavailable, autoApprove: true, approve: { _, _ in true }).run(pin)
    #expect(result.status == .unsupported)
    #expect(unavailable.controlActions == [.expand])
    let another = try setup("Mute")
    let menu = await AgentRuntime(computer: another, autoApprove: true, approve: { _, _ in true })
      .run(try await plan("Show actions for this chat.", in: another))
    #expect(menu.items == ["Mute"])
    #expect(another.controlActions == [.expand])
  }

  @Test func aNamedReadOpensTheRequestedConversationBeforeAccessingOnlyItsVisibleMessages() async throws {
    func setup() throws -> FixtureComputer {
      try telegram(#"""
        [{"kind":"title","label":"Ava"},{"kind":"chat","label":"Design Team"},
         {"kind":"message","label":"Zoe","value":"First."},{"kind":"message","label":"Jo","value":"Second."}]
        """#)
    }
    for speech in ["Show me the last message in the Design Team chat on Telegram.",
                   "Read the latest message from Design Team on Telegram.",
                   "Telegram, open the Design Team chat and read the last message."] {
      let chat = try setup()
      let request = try await plan(speech, in: chat)
      #expect(request.command.preview.contains("Design Team"))
      let outcome = await AgentRuntime(computer: chat, autoApprove: true).run(request)
      #expect(outcome.status == .success, "\(speech) gave \(outcome.message)")
      #expect(outcome.items == ["Jo · Second."])
      #expect(chat.controlActions == [.select])
    }
    for speech in ["Summarize the Design Team chat in Telegram.", "Catch me up on the Design Team chat."] {
      let chat = try setup()
      let request = try await plan(speech, in: chat)
      let outcome = await AgentRuntime(computer: chat, autoApprove: true, rewrite: { source, _ in
        #expect(source == "Zoe · First.\nJo · Second.")
        return "Both messages arrived."
      }).run(request)
      #expect(outcome.status == .success, "\(speech) gave \(outcome.message)")
      #expect(outcome.items == ["Both messages arrived."])
      #expect(chat.controlActions == [.select])
    }
    let missing = try setup()
    let request = try await plan("Show the last message from Blake in Telegram.", in: missing)
    let result = await AgentRuntime(computer: missing, autoApprove: true).run(request)
    #expect(result.items.isEmpty && result.status == .unsupported)
    #expect(missing.controlActions.isEmpty)
  }

  @Test func aGlobalSearchOffersFreshNumberedChatsWithoutOpeningAMessageHit() async throws {
    let chat = try FixtureComputer(data: Data(#"""
      {"app":"Telegram","bundleIdentifier":"ru.keepcoder.Telegram","active":true,
       "telegram":[{"kind":"search","label":"Search (⌘K)","value":""}],
       "telegramResults":[{"kind":"chat","label":"Alex Smith, @alexsmith","frame":[[10,73],[265,54]]},
                          {"kind":"chat","label":"Alex, confidential content, 9:41"},
                          {"kind":"chat","label":"Blake"},{"kind":"chat","label":"Alex Novak"}]}
      """#.utf8))
    let outcome = await AgentRuntime(computer: chat, autoApprove: true)
      .run(try await plan("Search Telegram for Alex.", in: chat))
    #expect(outcome.status == .success)
    #expect(outcome.items == ["Alex Smith · @alexsmith", "Alex Novak"])
    #expect(chat.controlActions == [.typeSearch])
    guard case .telegramChoices(let frames, true) = outcome.presentation else {
      Issue.record("Offer the matching chats immediately")
      return
    }
    #expect(frames == [CGRect(x:10,y:73,width:265,height:54), nil])
  }

  @Test func tellingSomeoneSomethingOnlyUsesAnUnambiguousRecipientAndReviewsBeforeTyping() async throws {
    for speech in ["Tell Zoe on Telegram that I am running late.",
                   "Message Zoe on Telegram I am running late.",
                   "Telegram, tell Zoe I am running late.",
                   "Tell Zoe I am running late.",
                   "Send Zoe a Telegram message saying I am running late.",
                   "Telegram, message Zoe, I am running late."] {
      let chat = try telegram(#"""
        [{"kind":"title","label":"Original"},{"kind":"chat","label":"Zoe"},
         {"kind":"composer","label":"Message…","value":""}]
        """#)
      let request = try await plan(speech, in: chat)
      var approvals = 0
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { text, destination in
        approvals += 1
        #expect(destination.hasSuffix("Zoe"))
        #expect(text.contains("I am running late."))
        return true
      }).run(request)
      #expect(result.status == .success && approvals == 1, "\(speech) gave \(result.message)")
      #expect(chat.enteredFieldText == "I am running late.")
      #expect(chat.controlActions == [.select, .typeText])
    }
    let ambiguous = try telegram(#"""
      [{"kind":"chat","label":"Zoe"},{"kind":"chat","label":"Zoe Lee"},
       {"kind":"search","label":"Search","value":""},{"kind":"composer","label":"Message…","value":""}]
      """#)
    for speech in ["Tell Zoe Lee I am running late.", "Message Sam some private text.",
                   "Tell Zoe via Slack that I am running late."] {
      if let request = try? await plan(speech, in: ambiguous) {
        let outcome = await AgentRuntime(computer: ambiguous, autoApprove: true, clarify: { _, _ in 0 },
                                         approve: { _, _ in true }).run(request)
        #expect(outcome.status != .success)
      }
    }
    #expect(ambiguous.controlActions.isEmpty)
    #expect(ambiguous.enteredSearchText == nil)
  }

  @Test func spokenDraftEditsUseTheOriginalTextAndReviewTheProposedResult() async throws {
    let source = "Meet me here on Friday at 18:30."
    func setup() throws -> FixtureComputer {
      try telegram("""
        [{"kind":"title","label":"Zoe"},{"kind":"composer","label":"Message…","value":"\(source)"}]
        """)
    }
    for (speech, edited) in [("Replace Friday with Monday in my draft.", "Meet me here on Monday at 18:30."),
                              ("Shorten this draft.", "Meet Friday at 18:30."),
                              ("Make my draft friendlier.", "Please meet me here on Friday at 18:30.")] {
      let chat = try setup()
      var reviews = 0
      let plan = try await plan(speech, in: chat)
      let response = await AgentRuntime(computer: chat, autoApprove: true, rewrite: { original, _ in
        #expect(original == source)
        #expect(!speech.hasPrefix("Replace"))
        return edited
      }, approve: { preview, destination in
        #expect(destination.contains("Zoe"))
        #expect(preview.contains(source) && preview.contains(edited))
        reviews += 1
        return true
      }).run(plan)
      #expect(reviews == 1 && response.status == .success)
      #expect(chat.enteredFieldText == edited)
      #expect(chat.controlActions == [.typeText])
    }
    for changed in ["Meet at 19:45.", "/command 18:30", "Hi\n18:30"] {
      let chat = try setup()
      let outcome = await AgentRuntime(computer: chat, autoApprove: true, rewrite: { _, _ in changed },
                                       approve: { _, _ in true }).run(try await plan("Proofread my draft.", in: chat))
      #expect(outcome.status == .unsupported)
      #expect(chat.controlActions.isEmpty)
    }
  }

  @Test func spokenHomophonesStayInTelegramCommandsAndOutOfDictatedText() async throws {
    let chat = try telegram(#"[]"#)
    for (speech, canonical) in [
      ("Clear my draught.", "Clear my draft."),
      ("Send this draught.", "Send this draft."),
      ("Open Telegram and message Ewa saying Meet at the Draught House.", "Message Ewa on Telegram saying Meet at the Draught House.")
    ] {
      let command = try await plan(speech, in: chat).command
      let expected = try await plan(canonical, in: chat).command
      #expect(command.preview == expected.preview)
    }
  }

  @Test func unknownControlsNeedAnExplicitReviewAndRiskyShortcutsStayOutOfNumbers() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"button","label":"Explore"},
        {"kind":"button","label":"Start bot"},
        {"kind":"button","label":"React"},
        {"kind":"button","label":"Join group"},
        {"kind":"button","label":"Start voice chat"},
        {"kind":"button","label":"Vote"},
        {"kind":"button","label":"Enviar"},
        {"kind":"button","label":"Wyślij"},
        {"kind":"button","label":"Send without sound"},
        {"kind":"button","label":"Gift Premium"}
      ]
      """#)
    let list = await AgentRuntime(computer: chat).run(try await plan("Show numbers.", in: chat))
    #expect(list.items == ["Explore"])
    let select = try await plan("Tap Explore.", in: chat)
    let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, _ in
      #expect(preview.contains("Explore"))
      return false
    }).run(select)
    #expect(result.status == .denied)
    #expect(chat.controlActions.isEmpty)
  }

  @Test func aThreadReplyDoesNotLookUpARecipientNamedLastMessage() async throws {
    func setup(_ text: String = "") throws -> FixtureComputer {
      try FixtureComputer(data: Data("""
        {"app":"Telegram","bundleIdentifier":"ru.keepcoder.Telegram","active":true,
         "telegram":[{"kind":"title","label":"Zoe"},{"kind":"chat","label":"Last message"},
                     {"kind":"message","label":"Zoe","value":"Sensitive body."},
                     {"kind":"composer","label":"Message…","value":"\(text)"}],
         "telegramMenu":[{"kind":"menuItem","label":"Reply"},{"kind":"menuItem","label":"Forward"}]}
        """.utf8))
    }
    for (speech, allow) in [("Reply to the last message saying Let's go tomorrow.", true),
                            ("Draft a reply to the latest message saying Let's go tomorrow.", false)] {
      let chat = try setup()
      var prompts: [String] = []
      let outcome = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, destination in
        #expect(destination.contains("Zoe"))
        #expect(!preview.contains("Sensitive body."))
        prompts.append(preview)
        return prompts.count == 1 || allow
      }).run(try await plan(speech, in: chat))
      #expect(outcome.status == (allow ? .success : .denied))
      #expect(prompts.count == 2)
      #expect(prompts.last?.contains("Let's go tomorrow.") == true)
      #expect(chat.controlActions == (allow ? [.expand, .invokeMenu, .typeText] : [.expand, .invokeMenu]))
      #expect(chat.enteredSearchText == nil)
    }
    let busy = try setup("Existing draft.")
    let stop = await AgentRuntime(computer: busy, autoApprove: true, approve: { _, _ in true })
      .run(try await plan("Reply to the last message saying hello.", in: busy))
    #expect(stop.status == .unsupported)
    #expect(busy.controlActions.isEmpty)
  }

  @Test func navigationCanOpenANewPaneOrMenuWhileItsButtonStaysVisible() {
    let before = [TelegramElement(.button, "More"), TelegramElement(.button, "Settings"),
                  TelegramElement(.chat, "Zoe", unread: 2), TelegramElement(.title, "Zoe")]
    func changed(_ after: [TelegramElement]) -> Bool {
      TelegramScreen.navigationChanged(from: before, to: after, pressed: "More")
    }
    #expect(changed(before + [TelegramElement(.menuItem, "Pin")]))
    #expect(changed(before + [TelegramElement(.button, "Back"), TelegramElement(.button, "Edit Profile")]))
    #expect(changed([TelegramElement(.button, "Settings"), TelegramElement(.button, "Done")]))
    #expect(!changed(before))
    #expect(!changed(before + [TelegramElement(.button, "Jump to latest")]))
    #expect(!changed(before + [TelegramElement(.chat, "New name", unread: 5)]))
    #expect(!changed([TelegramElement(.button, "Settings")]))
  }

  @Test func spokenControlsCanUseConjunctionsAndPunctuationWithoutChangingNumberedChoices() async throws {
    let chat = try telegram(#"""
      [{"kind":"button","label":"Privacy & Security…"},{"kind":"button","label":"Stickers & GIFs"}]
      """#)
    for speech in ["Click Privacy and Security.", "Tap the Stickers and GIFs button."] {
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, _ in
        preview.contains("&")
      }).run(try await plan(speech, in: chat))
      #expect(result.status == .success, "\(speech) gave \(result.message)")
    }
    let changed = try telegram(#"[{"kind":"button","label":"New & Different"}]"#)
    let request = try await Planner.plan("Choose number one.", dictated: true, foreground: changed.app,
                                          additionalApps: changed.apps, numberedButtons: ["New and Different"])
    let stale = await AgentRuntime(computer: changed, autoApprove: true, approve: { _, _ in true }).run(request)
    #expect(stale.status != .success)
    #expect(changed.controlActions.isEmpty)
  }

  @Test func aPartialSpokenControlNameOffersFreshChoicesInsteadOfPressingAnything() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"button","label":"Notifications & Sounds"},
        {"kind":"button","label":"Notification settings"},
        {"kind":"button","label":"Delete notifications"},
        {"kind":"chat","label":"Notification group"},
        {"kind":"button","label":"General"}
      ]
      """#)
    let request = try await plan("Tap notification.", in: chat)
    let options = await AgentRuntime(computer: chat, autoApprove: true).run(request)
    #expect(options.status == .success)
    #expect(options.items == ["Notifications & Sounds", "Notification settings"])
    #expect(options.message.contains("Choose number"))
    #expect(chat.controlActions.isEmpty)
    let select = try await Planner.plan("Choose number two.", dictated: true, foreground: chat.app,
                                        additionalApps: chat.apps, numberedButtons: options.items)
    let action = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, _ in
      preview.contains("Notification settings")
    }).run(select)
    #expect(action.status == .success)
    #expect(chat.controlActions == [.pressButton])
    let previous = try await Planner.plan("Choose number two.", dictated: true, foreground: chat.app,
                                         additionalApps: chat.apps, numberedButtons: options.items)
    let stale = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(previous)
    #expect(stale.status == .unsupported)
    #expect(chat.controlActions == [.pressButton])
  }

  @Test func everydayPhrasingHasTheSameTelegramDestinationAndPayload() async throws {
    let chat = try telegram(#"[]"#)
    for (speech, canonical) in [
      ("Show me my unread messages on Telegram.", "List unread chats."),
      ("Open my unread chats.", "List unread chats."),
      ("Open my chat with Chris.", "Open the Chris chat."),
      ("Next conversation, please.", "Next chat."),
      ("Write Alex a message saying hello.", "Message Alex saying hello."),
      ("Send Alex a message saying hello.", "Message Alex saying hello."),
      ("Text Alex on Telegram that I'm on my way.", "Message Alex saying I'm on my way."),
      ("Reply with sounds good.", "Reply saying sounds good."),
      ("Find Friday in this chat.", "Search this chat for Friday."),
      ("Search for a message in this chat about Friday.", "Search this chat for Friday."),
      ("Find messages about hiring in Telegram.", "Search Telegram for hiring."),
      ("Summarize what I missed.", "Catch me up."),
      ("Switch to settings.", "Open Telegram settings.")
    ] {
      let expected = try await plan(canonical, in: chat)
      do {
        let result = try await plan(speech, in: chat)
        #expect(result.command.preview == expected.command.preview, "\(speech) gave \(result.command.preview)")
      } catch {
        Issue.record("Did not understand \(speech) · \(error)")
      }
    }
    for speech in ["Tell Zoe in Slack that I am here.", "Message Zoe on WhatsApp saying hello.",
                   "Find a message in Mail.", "Send the last message to Zoe."] {
      if let other = try? await plan(speech, in: chat) {
        #expect(other.command.route != .telegram, "\(speech) gave \(other.command.preview)")
      }
    }
  }

  @Test func aGridCanShowAnyVisibleMessagesActionsWithoutOpeningItsLinksOrReadingItsText() async throws {
    let chat = try FixtureComputer(data: Data(#"""
      {"app":"Telegram","bundleIdentifier":"ru.keepcoder.Telegram","active":true,
       "telegram":[{"kind":"title","label":"Zoe"},
                   {"kind":"message","label":"Private sender","value":"Private message","frame":[[300,130],[550,80]]},
                   {"kind":"message","label":"Other","value":"other","frame":[[300,220],[550,60]]}],
       "telegramMenu":[{"kind":"menuItem","label":"Reply"},{"kind":"menuItem","label":"Delete"}]}
      """#.utf8))
    let point = CGPoint(x: 450, y: 170), frame = CGRect(x: 0, y: 0, width: 900, height: 600)
    for (action, expected) in [(TelegramRequest.CellAction.identify, Status.success), (.press, .unsupported), (.menu, .success)] {
      let request = try Planner.telegramCell(action, point: point, window: frame, foreground: chat.app)
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { preview, _ in
        #expect(!preview.contains("Private"))
        #expect(preview.contains("Zoe"))
        return true
      }).run(request)
      #expect(result.status == expected)
      #expect(!result.message.contains("Private"))
      if action == .identify { #expect(result.message.contains("2 from the bottom")) }
      if action == .menu { #expect(result.items == ["Reply"]) }
    }
    #expect(chat.controlActions == [.expand])
  }

  @Test func aStatuslessSavedMessagesHeaderIsDistinctFromItsChatListRow() {
    // The Mac client uses a 40 pt header pill and omits AXValue for an
    // empty status. Fixtures use coordinates on a secondary display.
    let window = CGRect(x: -1140, y: 180, width: 900, height: 630)
    let header = CGRect(x: -802, y: 192, width: 265, height: 40)
    func isHeader(_ label: String, _ rect: CGRect, status: Bool = false) -> Bool {
      TelegramScreen.isHeader(rect, in: window, label: label, hasStatus: status)
    }
    #expect(isHeader("Saved Messages", header))
    #expect(isHeader("Zapisane wiadomości", header))
    #expect(isHeader("Zoe", header, status: true))
    #expect(!isHeader("Saved Messages", CGRect(x: -1130, y: 213, width: 292, height: 66)))
    #expect(!isHeader("Saved Messages", header.offsetBy(dx: 0, dy: 135)))
    #expect(!isHeader("Settings", header))
    #expect(!isHeader("Saved Messages", CGRect(x: -810, y: 192, width: 40, height: 40)))
  }

  @Test func aNamedConversationSearchVerifiesTheDestinationAndKeepsTheQueryOutOfGlobalSearch() async throws {
    for speech in ["Search the Design chat for Friday.", "Find Friday in the Design conversation on Telegram."] {
      let app = try telegram(#"""
        [
          {"kind":"title","label":"Zoe"},
          {"kind":"chat","label":"Design"},
          {"kind":"composer","label":"Message…","value":"Existing draft"},
          {"kind":"showSearch","label":"Global Search"},
          {"kind":"showChatSearch","label":"Find"}
        ]
        """#)
      let request = try await plan(speech, in: app)
      let denied = await AgentRuntime(computer: app, approve: { _, _ in false }).run(request)
      #expect(denied.status == .denied)
      #expect(app.controlActions.isEmpty)
      let outcome = await AgentRuntime(computer: app, autoApprove: true).run(request)
      #expect(outcome.status == .success)
      #expect(app.controlActions == [.select, .showFind, .typeSearch])
      #expect(app.enteredSearchText == "Friday")
      #expect(app.enteredFieldText == nil)
    }

    let duplicate = try telegram(#"""
      [{"kind":"title","label":"Zoe"},{"kind":"chat","label":"Design"},{"kind":"chat","label":"Design"},
       {"kind":"showSearch","label":"Global Search"},{"kind":"showChatSearch","label":"Find"}]
      """#)
    let request = try await plan("Search the Design chat for Friday.", in: duplicate)
    let result = await AgentRuntime(computer: duplicate, autoApprove: true).run(request)
    #expect(result.status != .success)
    #expect(duplicate.controlActions.isEmpty)
  }

  @Test func aNewDuplicateRecipientCannotReuseAnApprovedChatName() {
    let reviewed = TelegramElement(.chat, "Design, 3")
    let sameName = TelegramElement(.chat, "design, @design_work")
    let differentChat = TelegramElement(.chat, "Zoe")
    let currentTitle = TelegramElement(.title, "Design")
    #expect(reviewed.isUniqueChat(in: [reviewed, differentChat, currentTitle]))
    #expect(!reviewed.isUniqueChat(in: [reviewed, sameName, currentTitle]))
    #expect(!reviewed.isUniqueChat(in: [differentChat, currentTitle]))
    #expect(!reviewed.isUniqueChat(in: [sameName]))
  }

  @Test func exploreAndExitSearchResultsWithoutTouchingOtherCancelButtons() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"title","label":"Design"},
        {"kind":"chatSearch","label":"Search","value":"Friday","frame":[[390,75],[210,25]]},
        {"kind":"resultCount","label":"1 of 3","frame":[[633,80],[48,17]]},
        {"kind":"button","label":"Previous","frame":[[606,76],[21,23]]},
        {"kind":"button","label":"Next","frame":[[685,76],[21,23]]},
        {"kind":"button","label":"Cancel","frame":[[745,76],[21,23]]},
        {"kind":"button","label":"Cancel","frame":[[220,546],[32,26]]}
      ]
      """#)
    for (speech, hint) in [
      ("Show the next search result.", "2 of 3"),
      ("Older match.", "3 of 3"),
      ("Previous result.", "2 of 3"),
      ("Newer result.", "1 of 3"),
      ("Close this chat search.", "closed")
    ] {
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true).run(request)
      #expect(result.status == .success)
      #expect(result.message.contains(hint))
    }
    #expect(chat.controlActions == Array(repeating: .pressButton, count: 5))
    #expect(chat.enteredSearchText == nil)
    #expect(chat.enteredFieldText == nil)
    let request = try await plan("Close chat search.", in: chat)
    let missing = await AgentRuntime(computer: chat, autoApprove: true).run(request)
    #expect(missing.status != .success)
    #expect(chat.controlActions.count == 5)
  }

  @Test func dismissAnOpenMenuByVoiceWithoutChoosingAnItemOrClosingTheChat() async throws {
    for speech in ["Close the menu.", "Dismiss this context menu in Telegram.", "Go back."] {
      let chat = try telegram(#"""
        [{"kind":"title","label":"Zoe"},{"kind":"menuItem","label":"Delete"},
         {"kind":"menuItem","label":"Reply"},{"kind":"button","label":"Back"}]
        """#)
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true).run(request)
      #expect(result.status == .success)
      #expect(result.message.contains("Menu closed"))
      #expect(chat.controlActions.count == 1)
      #expect(!chat.controlActions.contains(.invokeMenu))
      #expect(!chat.controlActions.contains(.pressButton))
      let closeAgain = try await plan("Close menu.", in: chat)
      let missing = await AgentRuntime(computer: chat, autoApprove: true).run(closeAgain)
      #expect(missing.status != .success)
      #expect(chat.controlActions.count == 1)
    }
  }

  @Test func spokenPositionsChooseOneVisibleConversationWithoutSearchingForWordsLikeFirst() async throws {
    let chat = try telegram(#"""
      [
        {"kind":"title","label":"Zoe"},
        {"kind":"chat","label":"Zoe"},
        {"kind":"chat","label":"Design","unread":2},
        {"kind":"chat","label":"Rob"},
        {"kind":"chat","label":"Project team","unread":1}
      ]
      """#)
    for (speech, title) in [
      ("Open the first unread chat in Telegram.", "Design"),
      ("Open the second unread conversation.", "Project team"),
      ("Go to the top chat.", "Zoe"),
      ("Show me the third chat.", "Rob"),
      ("Open the last visible chat.", "Project team")
    ] {
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true).run(request)
      #expect(result.status == .success)
      #expect(result.message.contains(title))
    }
    let missing = try await plan("Open the third unread chat.", in: chat)
    let result = await AgentRuntime(computer: chat, autoApprove: true).run(missing)
    #expect(result.status == .unsupported)
    #expect(chat.controlActions == Array(repeating: .select, count: 5))
    #expect(chat.enteredSearchText == nil)
  }

  @Test func conversationalRequestsKeepNamesAndSearchTermsIntact() async throws {
    let chat = try telegram(#"[]"#)
    for (speech, concise) in [
      ("Open Telegram and show all my unread messages.", "Show my unread chats."),
      ("Do I have any unread messages in Telegram?", "List unread chats."),
      ("What's new in Telegram?", "List unread chats."),
      ("Telegram, please show my chats.", "List chats."),
      ("Search my Telegram messages for ticket.", "Search Telegram for ticket."),
      ("Look up Zoe in Telegram.", "Search Telegram for Zoe."),
      ("Look for Zoe on Telegram.", "Search Telegram for Zoe."),
      ("Mute notifications for the Design chat.", "Mute the Design chat."),
      ("Unmute notifications in this conversation.", "Unmute this chat."),
      ("What is my draft?", "Show my draft."),
      ("Go back to my chats.", "Go back.")
    ] {
      let expected = try await plan(concise, in: chat)
      do {
        let request = try await plan(speech, in: chat)
        #expect(request.command.preview == expected.command.preview, "\(speech) gave \(request.command.preview)")
      } catch {
        Issue.record("Did not recognize \(speech) · \(error)")
      }
    }
  }

  @Test func aSpokenPathFollowsActualControlsAndStopsAtTheFirstUnverifiedPanel() async throws {
    let labels = #"""
      [
        {"kind":"button","label":"Settings"},
        {"kind":"button","label":"Privacy & Security"},
        {"kind":"button","label":"Phone Number"},
        {"kind":"toggle","label":"Compact View","value":"on"},
        {"kind":"chat","label":"Phone Number"}
      ]
      """#
    let speech = "Open Telegram settings, then privacy and security, then phone number."
    let chat = try telegram(labels)
    let request = try await plan(speech, in: chat)
    var prompts: [String] = []
    let outcome = await AgentRuntime(computer: chat, autoApprove: true, approve: { text, _ in
      prompts.append(text)
      return true
    }).run(request)
    #expect(outcome.status == .success)
    #expect(prompts.count == 2)
    #expect(chat.controlActions == [.pressButton, .pressButton, .pressButton])

    let settings = try telegram(labels)
    let toggle = try await plan("Go to settings then privacy and security then turn off compact view.", in: settings)
    let stopped = await AgentRuntime(computer: settings, autoApprove: true, approve: { _, _ in false }).run(toggle)
    #expect(stopped.status == .denied)
    #expect(settings.controlActions == [.pressButton])

    let limited = try telegram(labels)
    let partial = try await plan("Open Telegram settings then privacy then phone number.", in: limited)
    let options = await AgentRuntime(computer: limited, autoApprove: true).run(partial)
    #expect(options.items == ["Privacy & Security"])
    #expect(limited.controlActions == [.pressButton])

    let danger = try telegram(labels)
    for words in ["Open Telegram settings then delete account.", "Open Telegram settings then send this draft.",
                  "Go to settings then turn off compact view then phone number in Telegram."] {
      if let plan = try? await plan(words, in: danger) {
        let outcome = await AgentRuntime(computer: danger, autoApprove: true, approve: { _, _ in true }).run(plan)
        #expect(outcome.status != .success)
      }
    }
    #expect(danger.controlActions.isEmpty)
  }

  @Test func spokenControlsAndSectionsDoNotNeedToBeInAnAppSpecificDictionary() async throws {
    for speech in ["Take me to wallpaper and themes.", "Go to wallpaper and themes.",
                   "Click on the Wallpaper and Themes button.", "Show me the wallpaper and themes section.",
                   "Open the wallpaper and themes page.", "Tap on Wallpaper and Themes."] {
      let chat = try telegram(#"""
        [{"kind":"button","label":"Wallpaper & Themes…"},{"kind":"chat","label":"Wallpaper and Themes"}]
        """#)
      do {
        let request = try await plan(speech, in: chat)
        let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(request)
        #expect(result.status == .success)
        #expect(chat.controlActions == [.pressButton])
      } catch {
        Issue.record("Did not recognize \(speech) · \(error)")
      }
    }
    let menu = try telegram(#"""
      [{"kind":"menuItem","label":"Settings"},{"kind":"menuItem","label":"Wallpaper"}]
      """#)
    let request = try await plan("Open Telegram settings then Wallpaper.", in: menu)
    let outcome = await AgentRuntime(computer: menu, autoApprove: true, approve: { _, _ in true }).run(request)
    #expect(outcome.status != .success)
    #expect(menu.controlActions.isEmpty)
    let other = try await plan("Go to Calculator.", in: menu)
    #expect(other.command.route != .telegram)
  }

  @Test func aSpokenMessageMayMentionALocationWithoutBecomingAnAppOrSearchInstruction() async throws {
    for (speech, text) in [
      ("Tell Zoe I am in London.", "I am in London."),
      ("Tell Zoe that I'm on my way.", "I'm on my way."),
      ("Message Zoe I am on my way.", "I am on my way."),
      ("Text Zoe that I am here.", "I am here."),
      ("Reply to Zoe with I'll be there.", "I'll be there."),
      ("Reply to Zoe: I am available.", "I am available."),
      ("Send Zoe a message that I'll be late.", "I'll be late."),
      ("Write to Zoe that I am available at five.", "I am available at five."),
      ("Draft a reply that I can make Friday.", "I can make Friday.")
    ] {
      let chat = try telegram(#"""
        [{"kind":"title","label":"Zoe"},{"kind":"chat","label":"Zoe"},{"kind":"composer","label":"Message…","value":""}]
        """#)
      do {
        let request = try await plan(speech, in: chat)
        let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(request)
        #expect(result.status == .success)
        #expect(chat.enteredFieldText == text, "\(speech) became \(chat.enteredFieldText ?? "nothing")")
        #expect(chat.controlActions == [.typeText])
      } catch {
        Issue.record("Did not recognize \(speech) · \(error)")
      }
    }
  }

  @Test func jumpingToLatestUsesOnlyTheVisibleScrollControl() async throws {
    for speech in ["Scroll to the bottom.", "Jump to the latest messages.", "Go to the bottom of the chat in Telegram."] {
      let chat = try telegram(#"""
        [{"kind":"title","label":"Zoe"},{"kind":"button","label":"Scroll to Bottom"},
         {"kind":"chat","label":"Scroll to Bottom"},{"kind":"button","label":"Next"}]
        """#)
      let request = try await plan(speech, in: chat)
      let result = await AgentRuntime(computer: chat, autoApprove: true, approve: { _, _ in true }).run(request)
      #expect(result.status == .success)
      #expect(chat.controlActions == [.pressButton])
    }
    let title = TelegramElement(.title, "Zoe")
    let button = TelegramElement(.button, "Scroll to Bottom")
    let initial = [title, button]
    #expect(TelegramScreen.navigationChanged(from: initial, to: [title], pressed: button.label))
    #expect(!TelegramScreen.navigationChanged(from: initial, to: [], pressed: button.label))
    #expect(!TelegramScreen.navigationChanged(from: initial, to: initial, pressed: button.label))
  }

  @Test func helpInTheCurrentChatShowsActionsThatDoNotRequireGuessingControlNames() async throws {
    let chat = try telegram(#"[]"#)
    for words in ["What can I do in this chat?", "What can I say in this conversation?", "Show Telegram commands."] {
      let request = try await plan(words, in: chat)
      let response = await AgentRuntime(computer: chat).run(request)
      #expect(request.command.route == .guide)
      #expect(response.items.contains("Open Telegram settings, then Privacy and Security"))
      #expect(response.items.contains("Close chat search in Telegram"))
      #expect(response.items.contains("Open the first unread chat in Telegram"))
      #expect(response.items.contains("Show numbers in Telegram"))
    }
    #expect(chat.controlActions.isEmpty)
  }

  @Test func gridCanScrollASettingsPaneWithoutClickingTheControlAtItsCenter() async throws {
    let app = try telegram(#"""
      [
        {"kind":"scrollRegion","label":"Sidebar","frame":[[0,60],[300,540]]},
        {"kind":"scrollRegion","label":"Right panel","frame":[[300,60],[600,540]]},
        {"kind":"toggle","label":"Sounds","value":"on","frame":[[710,280],[80,40]]}
      ]
      """#)
    let window = CGRect(x: 0, y: 0, width: 900, height: 600)
    for action: TelegramRequest.CellAction in [.scrollUp, .scrollDown] {
      let request = try Planner.telegramCell(action, point: CGPoint(x: 750, y: 300), window: window, foreground: app.app)
      let result = await AgentRuntime(computer: app, approve: { preview, target in
        #expect(preview.contains(action == .scrollUp ? "up" : "down"))
        #expect(target.contains("Right panel"))
        return true
      }).run(request)
      #expect(result.status == .success)
    }
    let missing = try Planner.telegramCell(.scrollUp, point: CGPoint(x: 600, y: 32), window: window, foreground: app.app)
    let response = await AgentRuntime(computer: app, autoApprove: true).run(missing)
    #expect(response.status == .unsupported)
    #expect(app.controlActions == [.scroll, .scroll])
  }

  @Test func helpHereUsesCurrentTelegramControlsWithoutExposingMessagesOrGuessingButtons() async throws {
    let chat = try telegram(#"""
      [{"kind":"title","label":"Zoe"}, {"kind":"chat","label":"Private group","unread":2},
       {"kind":"message","label":"Zoe","value":"Private message"}, {"kind":"composer","label":"Message","value":"Private draft"},
       {"kind":"button","label":"Send"}, {"kind":"button","label":"Delete chat"}]
      """#)
    let menu = try telegram(#"""
      [{"kind":"title","label":"Private group"}, {"kind":"menuItem","label":"Reply"},
       {"kind":"menuItem","label":"Copy","enabled":false}, {"kind":"menuItem","label":"Forward"},
       {"kind":"menuItem","label":"Close this menu then send a message"}]
      """#)
    for (app, words, expected) in [(chat, "What can I do here?", ["Read the last message", "Show my unread chats", "Show my draft"]),
                                   (menu, "What commands work here?", ["Click Reply", "Close menu"])] {
      let request = try await plan(words, in: app)
      let result = await AgentRuntime(computer: app).run(request)
      #expect(result.status == .success)
      #expect(expected.allSatisfy(result.items.contains))
      #expect(result.items.contains("Show numbers"))
      if app === menu { #expect(!result.items.contains("Read the last message")) }
      let report = result.message + result.items.joined()
      for blocked in ["private", "send", "forward", "delete", "copy", "zoe"] {
        #expect(!report.localizedCaseInsensitiveContains(blocked))
      }
      for suggestion in result.items { _ = try await plan(suggestion, in: app) }
      #expect(app.controlActions.isEmpty)
    }
  }
}
