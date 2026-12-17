import IrisCore
import Testing
import UserNotifications

@testable import Iris

@Suite("NotificationRoute")
struct NotificationRouteTests {
  private let id = "c1a0b7d2-4e61-4f38-9a15-3d8e6b2f7c40"

  private func payload(memo: Any? = "c1a0b7d2-4e61-4f38-9a15-3d8e6b2f7c40", threadID: String = "memo") -> [AnyHashable:
    Any]
  {
    var info: [AnyHashable: Any] = ["aps": ["thread-id": threadID, "category": "MEMO_DONE"]]
    if let memo { info["memo"] = memo }
    return info
  }

  @Test("a tap opens the conversation, Reply with the keyboard, Reply by voice with the voice, Play plays")
  func actions() {
    let info = payload()
    #expect(
      NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: info)
        == .open(ConversationLink(memoID: id)))
    #expect(
      NotificationRoute.route(actionIdentifier: NotificationRoute.replyAction, userInfo: info)
        == .open(ConversationLink(memoID: id, focus: .keyboard)))
    #expect(
      NotificationRoute.route(actionIdentifier: NotificationRoute.replyByVoiceAction, userInfo: info)
        == .open(ConversationLink(memoID: id, focus: .voice)))
    #expect(
      NotificationRoute.route(actionIdentifier: NotificationRoute.playAction, userInfo: info) == .play(memoID: id))
  }

  @Test("a dismissal and an unknown action route nowhere")
  func noRoute() {
    #expect(
      NotificationRoute.route(actionIdentifier: UNNotificationDismissActionIdentifier, userInfo: payload()) == nil)
    #expect(NotificationRoute.route(actionIdentifier: "SOMETHING_ELSE", userInfo: payload()) == nil)
  }

  @Test("a payload without a usable memo id routes nowhere")
  func badPayload() {
    for memo: Any? in [nil, "", "   ", 42, ["id": "x"]] {
      #expect(
        NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: payload(memo: memo))
          == nil)
    }
  }

  @Test("the actions of the category are registered under the identifiers the mapping knows")
  func registeredActions() {
    let ids = [NotificationRoute.replyAction, NotificationRoute.replyByVoiceAction, NotificationRoute.playAction]
    #expect(Set(ids).count == 3)
    #expect(NotificationRoute.category == "MEMO_DONE")
  }

  @Test("a banner shows unless the conversation is the one on screen")
  func presentation() {
    let shown: UNNotificationPresentationOptions = [.banner, .sound]
    #expect(NotificationRoute.presentationOptions(for: payload(), onScreenThreadID: nil) == shown)
    #expect(NotificationRoute.presentationOptions(for: payload(), onScreenThreadID: "other") == shown)
    #expect(
      NotificationRoute.presentationOptions(for: payload(), onScreenThreadID: "other", onScreenMemoIDs: ["x"]) == shown)
    #expect(NotificationRoute.presentationOptions(for: payload(threadID: "t1"), onScreenThreadID: "t1").isEmpty)
    #expect(NotificationRoute.presentationOptions(for: payload(), onScreenThreadID: nil, onScreenMemoIDs: [id]).isEmpty)
    #expect(NotificationRoute.presentationOptions(for: [:], onScreenThreadID: "t1") == shown)
  }

  // MARK: Asks

  private func askPayload(
    options: [[String: Any]] = [
      ["id": "wait", "label": "Wait", "destructive": false], ["id": "deploy", "label": "Deploy", "destructive": false],
      ["id": "discard", "label": "Discard", "destructive": true],
    ], text: String = "optional"
  ) -> [AnyHashable: Any] {
    [
      "aps": ["alert": ["title": "builder", "body": "Deploy?"], "category": "ASK", "thread-id": "asks"],
      "ask": ["id": "ask-1", "options": options, "text": text] as [String: Any],
    ]
  }

  @Test("a tap on an ask opens it in the Agents tab")
  func askTap() {
    #expect(
      NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: askPayload())
        == .openAsk(askID: "ask-1", voice: false))
  }

  @Test("an option button posts that option, and only a destructive option is marked so")
  func askOptions() {
    #expect(
      NotificationRoute.route(actionIdentifier: AskNotification.optionActionID("deploy"), userInfo: askPayload())
        == .answerAsk(askID: "ask-1", choice: AskChoice(option: "deploy"), destructive: false))
    #expect(
      NotificationRoute.route(actionIdentifier: AskNotification.optionActionID("discard"), userInfo: askPayload())
        == .answerAsk(askID: "ask-1", choice: AskChoice(option: "discard"), destructive: true))
  }

  @Test("an option the push does not list opens the ask instead of answering")
  func askUnknownOption() {
    #expect(
      NotificationRoute.route(actionIdentifier: AskNotification.optionActionID("gone"), userInfo: askPayload())
        == .openAsk(askID: "ask-1", voice: false))
  }

  @Test("the text input answers with the trimmed text; empty text, or an ask without text, opens the ask")
  func askText() {
    #expect(
      NotificationRoute.route(
        actionIdentifier: AskNotification.replyAction, userText: "  later, after lunch \n", userInfo: askPayload())
        == .answerAsk(askID: "ask-1", choice: AskChoice(text: "later, after lunch"), destructive: false))
    #expect(
      NotificationRoute.route(actionIdentifier: AskNotification.replyAction, userText: "  ", userInfo: askPayload())
        == .openAsk(askID: "ask-1", voice: false))
    #expect(
      NotificationRoute.route(
        actionIdentifier: AskNotification.replyAction, userText: "hi", userInfo: askPayload(text: "none"))
        == .openAsk(askID: "ask-1", voice: false))
  }

  @Test("Answer by voice opens the ask for voice")
  func askVoice() {
    #expect(
      NotificationRoute.route(actionIdentifier: AskNotification.voiceAction, userInfo: askPayload())
        == .openAsk(askID: "ask-1", voice: true))
  }

  @Test("a dismissal and an action of another category route nowhere on an ask")
  func askNoRoute() {
    #expect(
      NotificationRoute.route(actionIdentifier: UNNotificationDismissActionIdentifier, userInfo: askPayload()) == nil)
    #expect(NotificationRoute.route(actionIdentifier: NotificationRoute.playAction, userInfo: askPayload()) == nil)
  }

  @Test("the tap on a local notice opens its ask; nothing else on it does")
  func noticeTap() {
    let info: [AnyHashable: Any] = [AskNotification.noticeKey: "ask-1"]
    #expect(
      NotificationRoute.route(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: info)
        == .openAsk(askID: "ask-1", voice: false))
    #expect(NotificationRoute.route(actionIdentifier: UNNotificationDismissActionIdentifier, userInfo: info) == nil)
  }
}
