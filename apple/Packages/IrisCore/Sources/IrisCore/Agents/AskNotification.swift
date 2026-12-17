import Foundation

/// What an `ASK` push (`docs/server-replies-push.md` "Asks") becomes on the device: its action identifiers, the option
/// buttons and the card of the content extension. Pure, so the app (which routes an action) and the extension (which draws
/// the card and sets the buttons) read the payload one way.
public enum AskNotification {
  public static let category = "ASK"
  /// `ASK.option.<option id>`: the option ids are `[A-Za-z0-9._-]`, so the identifier carries the option and a button
  /// never depends on its position.
  public static let optionActionPrefix = "ASK.option."
  /// The text input action: the owner types an answer of their own.
  public static let replyAction = "ASK.reply"
  /// Opens the ask in the app to answer by voice.
  public static let voiceAction = "ASK.voice"
  /// A notification shows at most this many option buttons; the other options are answered in the app.
  public static let maxOptionButtons = 4

  public static func optionActionID(_ optionID: String) -> String { optionActionPrefix + optionID }

  public static func optionID(fromActionID identifier: String) -> String? {
    guard identifier.hasPrefix(optionActionPrefix) else { return nil }
    let id = String(identifier.dropFirst(optionActionPrefix.count))
    return id.isEmpty ? nil : id
  }

  /// The top-level `ask` object of a push, or `nil` for any other notification and for one without a usable id.
  public static func body(in userInfo: [AnyHashable: Any]) -> PushAsk.AskBody? {
    guard let raw = userInfo["ask"] as? [String: Any], JSONSerialization.isValidJSONObject(raw),
      let data = try? JSONSerialization.data(withJSONObject: raw),
      let body = try? JSONDecoder().decode(PushAsk.AskBody.self, from: data),
      !body.id.trimmingCharacters(in: .whitespaces).isEmpty
    else { return nil }
    return body
  }

  /// The id a silent `askClosed` push names.
  public static func closedAskID(in userInfo: [AnyHashable: Any]) -> String? {
    guard let id = userInfo["askClosed"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else {
      return nil
    }
    return id
  }

  /// The ask a local notice (`not sent yet`) belongs to; a tap on it opens that ask.
  public static let noticeKey = "askNotice"

  public static func noticeAskID(in userInfo: [AnyHashable: Any]) -> String? {
    guard let id = userInfo[noticeKey] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return id
  }

  /// The delivered notifications a closed ask takes away: the one delivered under its id (the collapse id) and any whose
  /// payload names it.
  public static func deliveredIdentifiers(
    closing askID: String, among delivered: [(identifier: String, userInfo: [AnyHashable: Any])]
  ) -> [String] {
    var identifiers = [askID]
    for notification in delivered where body(in: notification.userInfo)?.id == askID {
      identifiers.append(notification.identifier)
    }
    return Array(Set(identifiers)).sorted()
  }
}

/// One button of an ask notification.
public struct AskNotificationButton: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// Posts the option in the background.
    case option(id: String, label: String, destructive: Bool)
    /// A text input: what is typed is the answer.
    case reply
    /// Opens the app to answer by voice.
    case voice
  }

  public var identifier: String
  public var kind: Kind
}

/// What the expanded notification shows and offers, from the push alone and, once the extension has fetched the ask, with its
/// context, option details, the recommended option and the fallback line.
public struct AskNotificationContent: Hashable, Sendable {
  public var askID: String
  public var from: String
  public var question: String
  /// The ask's options, the recommended one first (the order is stable otherwise).
  public var options: [AskOption]
  public var text: AskTextMode
  public var context: String?
  public var fallback: AskFallback?
  public var expiresAt: Date?

  public init(
    askID: String, from: String, question: String, options: [AskOption], text: AskTextMode, context: String? = nil,
    fallback: AskFallback? = nil, expiresAt: Date? = nil
  ) {
    self.askID = askID
    self.from = from
    self.question = question
    self.options = Self.recommendedFirst(options)
    self.text = text
    self.context = context
    self.fallback = fallback
    self.expiresAt = expiresAt
  }

  /// `nil` for a notification that is no ask push.
  public init?(title: String, body: String, userInfo: [AnyHashable: Any]) {
    guard let ask = AskNotification.body(in: userInfo) else { return nil }
    self.init(
      askID: ask.id, from: title, question: body,
      options: ask.options.map { AskOption(id: $0.id, label: $0.label, destructive: $0.destructive) },
      text: AskTextMode(rawValue: ask.text) ?? .allowed)
  }

  /// Takes what the push does not carry from the ask as the server has it. An ask that is no longer open changes nothing: its
  /// notification is about to go.
  public mutating func enrich(with ask: Ask) {
    guard ask.state == .open, ask.id == askID else { return }
    options = Self.recommendedFirst(ask.options)
    text = ask.text
    context = ask.context
    fallback = ask.fallback
    expiresAt = ask.expiresAt
  }

  /// The buttons: the first four options, a text input and the voice entry when the ask takes text.
  public var buttons: [AskNotificationButton] {
    var buttons = options.prefix(AskNotification.maxOptionButtons).map {
      AskNotificationButton(
        identifier: AskNotification.optionActionID($0.id),
        kind: .option(id: $0.id, label: $0.label, destructive: $0.destructive))
    }
    if text != .off {
      buttons.append(AskNotificationButton(identifier: AskNotification.replyAction, kind: .reply))
      buttons.append(AskNotificationButton(identifier: AskNotification.voiceAction, kind: .voice))
    }
    return buttons
  }

  /// Options that have no button of their own.
  public var hiddenOptionCount: Int { max(0, options.count - AskNotification.maxOptionButtons) }

  private static func recommendedFirst(_ options: [AskOption]) -> [AskOption] {
    options.filter(\.recommended) + options.filter { !$0.recommended }
  }
}
