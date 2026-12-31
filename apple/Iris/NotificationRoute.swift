import Foundation
import IrisCore
import UserNotifications

/// What a tap on a `MEMO_DONE` or `ASK` notification, or on one of its actions, asks the app to do. Pure: the notification
/// center delegate (``PushAppDelegate``) is a thin shell around ``route(actionIdentifier:userText:userInfo:)``.
nonisolated enum NotificationRoute: Equatable {
  /// Open the conversation of the memo, with the given input forward.
  case open(ConversationLink)
  /// Speak the memo's reply and open nothing.
  case play(memoID: String)
  /// Post an answer to an ask in the background. `destructive` options need an unlocked phone.
  case answerAsk(askID: String, choice: AskChoice, destructive: Bool)
  /// Open the ask in the Agents tab (the notification's body, a voice answer, an answer that could not be given from here).
  case openAsk(askID: String, voice: Bool)

  static let category = "MEMO_DONE"
  static let replyAction = "MEMO_DONE.reply"
  static let replyByVoiceAction = "MEMO_DONE.replyByVoice"
  static let playAction = "MEMO_DONE.play"

  /// `nil` for a dismissal, an action this app does not know, and a payload without a usable top-level `memo` or `ask` id.
  /// `userText` is what a text input action carried.
  static func route(
    actionIdentifier: String, userText: String? = nil, userInfo: [AnyHashable: Any]
  ) -> NotificationRoute? {
    if let ask = AskNotification.body(in: userInfo) {
      return askRoute(actionIdentifier: actionIdentifier, userText: userText, ask: ask)
    }
    if let askID = AskNotification.noticeAskID(in: userInfo) {
      return actionIdentifier == UNNotificationDefaultActionIdentifier ? .openAsk(askID: askID, voice: false) : nil
    }
    guard let memoID = memoID(in: userInfo) else { return nil }
    switch actionIdentifier {
    case UNNotificationDefaultActionIdentifier: return .open(ConversationLink(memoID: memoID))
    case replyAction: return .open(ConversationLink(memoID: memoID, focus: .keyboard))
    case replyByVoiceAction: return .open(ConversationLink(memoID: memoID, focus: .voice))
    case playAction: return .play(memoID: memoID)
    default: return nil
    }
  }

  /// The route of an `ASK` notification: a tap opens the ask, an option button answers with that option (an option the push does
  /// not list opens the ask instead), the text input answers with its text and the voice button opens the ask.
  private static func askRoute(actionIdentifier: String, userText: String?, ask: PushAsk.AskBody) -> NotificationRoute?
  {
    let open = NotificationRoute.openAsk(askID: ask.id, voice: false)
    switch actionIdentifier {
    case UNNotificationDefaultActionIdentifier:
      return open
    case AskNotification.replyAction:
      let text = userText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !text.isEmpty, AskTextMode(rawValue: ask.text) != .off else { return open }
      return .answerAsk(askID: ask.id, choice: AskChoice(text: text), destructive: false)
    case AskNotification.voiceAction:
      return .openAsk(askID: ask.id, voice: true)
    default:
      guard let optionID = AskNotification.optionID(fromActionID: actionIdentifier) else { return nil }
      guard let option = ask.options.first(where: { $0.id == optionID }) else { return open }
      return .answerAsk(askID: ask.id, choice: AskChoice(option: option.id), destructive: option.destructive)
    }
  }

  /// The banner of a notification that arrives while the app is open: shown, unless the conversation it belongs to is the
  /// one on screen. The server's `thread-id` is the constant `memo` (it only groups banners), so the memo id is compared with
  /// the memos of the on-screen conversation as well. A ``CaptureNotice`` never shows: the open app says it itself.
  static func presentationOptions(
    for userInfo: [AnyHashable: Any], onScreenThreadID: String?, onScreenMemoIDs: Set<String> = []
  ) -> UNNotificationPresentationOptions {
    if userInfo[CaptureNotice.userInfoKey] != nil { return [] }
    let threadID = (userInfo["aps"] as? [AnyHashable: Any])?["thread-id"] as? String
    if let threadID, threadID == onScreenThreadID { return [] }
    // A post's alert names its conversation in `thread` (its `thread-id` is the constant that groups banners).
    if let thread = userInfo["thread"] as? String, thread == onScreenThreadID { return [] }
    if let memoID = memoID(in: userInfo), onScreenMemoIDs.contains(memoID) { return [] }
    return [.banner, .sound]
  }

  private static func memoID(in userInfo: [AnyHashable: Any]) -> String? {
    guard let id = userInfo["memo"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return id
  }
}
