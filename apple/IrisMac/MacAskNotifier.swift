import Foundation
import IrisCore
import UserNotifications
import os

/// What one open ask says in Notification Center: its sender and question, and the buttons `AskNotificationContent` gives the
/// iPhone's push (the options, recommended first and at most four, and a text input while the ask takes text). No voice entry:
/// the Mac has no dictation of an answer.
nonisolated struct MacAskNotification: Equatable, Sendable {
  let askID: String
  /// The connection the ask belongs to (`MemoNotifier/connectionID`): an action after a server switch is ignored.
  let connectionID: String
  let title: String
  let body: String
  let buttons: [AskNotificationButton]

  init(ask: Ask, connectionID: String) {
    let content = AskNotificationContent(
      askID: ask.id, from: ask.from, question: ask.question, options: ask.options, text: ask.text,
      context: ask.context, fallback: ask.fallback, expiresAt: ask.expiresAt)
    askID = ask.id
    self.connectionID = connectionID
    title = content.from
    body = content.question
    buttons = content.buttons.filter { $0.kind != .voice }
  }
}

/// What the owner is told after an answer from a banner button that did not go through, as a local notification.
nonisolated enum MacAskNotice: Equatable, Sendable {
  /// There was no connection: the answer is kept and goes out when the server answers again.
  case notSent
  /// The ask was answered (or closed) first.
  case alreadyAnswered
  /// The server refused the answer.
  case notAccepted
  /// The answer was neither sent nor kept.
  case notSaved

  var title: String {
    switch self {
    case .notSent:
      String(localized: "Answer not sent yet", comment: "Notice after an answer from a notification: no connection")
    case .alreadyAnswered:
      String(
        localized: "Already answered",
        comment: "Notice after an answer from a notification: the question was closed first")
    case .notAccepted:
      String(
        localized: "Answer not accepted", comment: "Notice after an answer from a notification: the server refused it")
    case .notSaved:
      String(
        localized: "Could not save your answer. Try again.",
        comment: "An answer to a question was neither sent nor kept on this Mac")
    }
  }

  var body: String {
    switch self {
    case .notSent:
      String(
        localized: "Iris sends it as soon as the server can be reached.",
        comment: "Body of the notice: the answer is kept")
    case .alreadyAnswered:
      String(
        localized: "Another device or a deadline was first. Click to see it.",
        comment: "Body of the notice: the question was closed first")
    case .notAccepted, .notSaved:
      String(localized: "Click to answer in Iris.", comment: "Body of the notice: the server refused the answer")
    }
  }
}

/// The notification centre behind ask banners: a port, so the notifier is tested without posting to the real one.
nonisolated protocol AskNotificationPoster: Sendable {
  /// The permission as it is now (the memo notifier asks for it; a banner is never the reason to prompt).
  func permission() async -> NotificationPermission
  func post(_ notification: MacAskNotification) async throws
  /// The asks whose banner Notification Center still shows, one an earlier run posted included. Notices are not ask banners.
  func shownAskIDs() async -> [String]
  /// Takes the ask's banner back (shown or still pending): the ask is closed.
  func withdraw(askID: String) async
  /// A notice that an answer from a button did not go through. A second notice for the same ask replaces the first.
  func postNotice(_ notice: MacAskNotice, askID: String, connectionID: String) async
}

/// Announces open asks. The first list of a connection is the baseline: what is open then is recorded, not announced (an ask
/// asked while the app was not running is not announced, as with memos), and a banner still shown for an ask it does not hold
/// open is taken back. Every later list announces the asks it newly holds, and
/// takes back the banner of an ask it no longer holds open (answered here, on another device, lapsed or withdrawn).
@MainActor
final class MacAskNotifier {
  private let poster: any AskNotificationPoster
  private(set) var connectionID: String
  /// The open asks that were announced, or recorded by the baseline.
  private var announced: Set<String> = []
  private var hasBaseline = false
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "ask-notifier")

  init(poster: any AskNotificationPoster, connectionID: String) {
    self.poster = poster
    self.connectionID = connectionID
  }

  /// The connection moved to another server: nothing announced belongs to this one. Banners of the old one are taken back by
  /// `MemoNotifier.withdrawForeignBanners` (they carry the connection id).
  func reset(connectionID: String) {
    self.connectionID = connectionID
    announced = []
    hasBaseline = false
  }

  /// `asks` are the asks that are open now.
  func reconcile(open asks: [Ask]) async {
    let open = Set(asks.map(\.id))
    guard hasBaseline else {
      hasBaseline = true
      announced = open
      // `announced`, not `open`: a later list may have posted a new ask while the banners were being read.
      for closed in await poster.shownAskIDs() where !announced.contains(closed) {
        await poster.withdraw(askID: closed)
      }
      return
    }
    for closed in announced.subtracting(open).sorted() {
      announced.remove(closed)
      await poster.withdraw(askID: closed)
    }
    for ask in asks.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) where !announced.contains(ask.id) {
      // Recorded before the first await: a second list arriving meanwhile must not post it again.
      announced.insert(ask.id)
      guard await poster.permission() == .allowed else { continue }
      do {
        try await poster.post(MacAskNotification(ask: ask, connectionID: connectionID))
      } catch {
        logger.error("ask banner not posted: \(String(describing: error), privacy: .public)")
        announced.remove(ask.id)
      }
    }
  }

  /// A button of a banner did not go through (see `MacAskAnswerer`).
  func notify(_ notice: MacAskNotice, askID: String) async {
    await poster.postNotice(notice, askID: askID, connectionID: connectionID)
  }
}

/// What a click on an ask banner means: the body opens the ask in the Agents view, an option button or the typed text answers.
nonisolated enum MacAskResponse: Equatable, Sendable {
  case open
  case answer(AskChoice)

  /// `nil` for a dismissal, an empty typed answer and an action this app did not offer.
  static func decode(actionIdentifier: String, userText: String?) -> MacAskResponse? {
    if actionIdentifier == UNNotificationDefaultActionIdentifier { return .open }
    if let option = AskNotification.optionID(fromActionID: actionIdentifier) {
      return .answer(AskChoice(option: option))
    }
    if actionIdentifier == AskNotification.replyAction {
      let text = userText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return text.isEmpty ? nil : .answer(AskChoice(text: text))
    }
    return nil
  }
}

/// Posts the answer of a banner button: stored before it is sent and removed only when the server settles it
/// (`AskAnswerDelivery`), so a lost connection never loses it, and an answer that did not go through says so in a notice.
struct MacAskAnswerer {
  enum Result: Equatable {
    /// The server took the answer.
    case sent
    /// No connection: the answer is kept and goes out with the next connect.
    case kept
    /// The ask was closed before the answer arrived.
    case alreadyAnswered
    /// The server refused it.
    case refused
    /// Neither the server nor this Mac has the answer, and a notice says so.
    case notSaved
  }

  let client: () -> any APIClient
  let store: any PendingAskAnswerStore
  let notify: (_ notice: MacAskNotice, _ askID: String) async -> Void

  func answer(askID: String, choice: AskChoice) async -> Result {
    let pending = PendingAskAnswer(askID: askID, choice: choice, createdAt: Date())
    switch await AskAnswerDelivery.submit(pending, api: client(), store: store) {
    case .answered:
      return .sent
    case .closed:
      await notify(.alreadyAnswered, askID)
      return .alreadyAnswered
    case .kept:
      await notify(.notSent, askID)
      return .kept
    case .refused:
      await notify(.notAccepted, askID)
      return .refused
    case .unsaved:
      await notify(.notSaved, askID)
      return .notSaved
    }
  }
}

/// `UNUserNotificationCenter` for ask banners. Each ask has a category of its own (`ASK.<id>`) because its buttons are its own
/// options; the categories are registered with the system just before the banner is posted. The actor owns the set of registered
/// categories and hands it over whole with no await between changing and setting it, so two asks posted or withdrawn together
/// never drop each other's category.
actor UserAskNotificationPoster: AskNotificationPoster {
  static let askIDKey = "askID"
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "notifications")
  private var categories: [String: UNNotificationCategory] = [:]
  /// Reads the categories a previous launch registered (the banners still shown from it keep their buttons), once.
  private var seeding: Task<Void, Never>?

  private func seedCategories(_ center: UNUserNotificationCenter) async {
    let task =
      seeding
      ?? Task {
        for existing in await center.notificationCategories() where categories[existing.identifier] == nil {
          categories[existing.identifier] = existing
        }
      }
    seeding = task
    await task.value
  }

  private static func categoryID(_ askID: String) -> String { "\(AskNotification.category).\(askID)" }

  func permission() async -> NotificationPermission {
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .notDetermined: .undetermined
    case .denied: .denied
    case .authorized, .provisional, .ephemeral: .allowed
    @unknown default: .denied
    }
  }

  func post(_ notification: MacAskNotification) async throws {
    let center = UNUserNotificationCenter.current()
    let category = UNNotificationCategory(
      identifier: Self.categoryID(notification.askID), actions: notification.buttons.map(Self.action),
      intentIdentifiers: [], options: [])
    await seedCategories(center)
    categories[category.identifier] = category
    center.setNotificationCategories(Set(categories.values))
    let content = UNMutableNotificationContent()
    content.title = notification.title
    content.body = notification.body
    content.sound = .default
    content.categoryIdentifier = category.identifier
    content.userInfo = [
      Self.askIDKey: notification.askID, UserNotificationPoster.connectionKey: notification.connectionID,
    ]
    // The ask id is the request id: a repeated post replaces the banner instead of stacking.
    try await center.add(UNNotificationRequest(identifier: notification.askID, content: content, trigger: nil))
  }

  func shownAskIDs() async -> [String] {
    // An ask banner's request id is its ask id; a notice (`ask-notice.<id>`) and a memo banner are not.
    await UNUserNotificationCenter.current().deliveredNotifications().compactMap {
      let request = $0.request
      return request.content.userInfo[Self.askIDKey] as? String == request.identifier ? request.identifier : nil
    }
  }

  func withdraw(askID: String) async {
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [askID])
    center.removePendingNotificationRequests(withIdentifiers: [askID])
    await seedCategories(center)
    categories[Self.categoryID(askID)] = nil
    center.setNotificationCategories(Set(categories.values))
  }

  func postNotice(_ notice: MacAskNotice, askID: String, connectionID: String) async {
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.sound = .default
    content.userInfo = [Self.askIDKey: askID, UserNotificationPoster.connectionKey: connectionID]
    do {
      try await UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: "ask-notice.\(askID)", content: content, trigger: nil))
    } catch {
      logger.error("ask notice not posted: \(String(describing: error), privacy: .public)")
    }
  }

  private static func action(for button: AskNotificationButton) -> UNNotificationAction {
    switch button.kind {
    case .option(_, let label, let destructive):
      // A destructive option asks for an unlocked Mac, as the iPhone's does for an unlocked phone.
      return UNNotificationAction(
        identifier: button.identifier, title: label,
        options: destructive ? [.destructive, .authenticationRequired] : [])
    case .reply, .voice:
      return UNTextInputNotificationAction(
        identifier: AskNotification.replyAction,
        title: String(localized: "Own answer", comment: "Banner button: type an answer of your own"), options: [],
        textInputButtonTitle: String(localized: "Send", comment: "Banner text field: sends the answer"),
        textInputPlaceholder: String(localized: "Your answer", comment: "Banner text field: placeholder"))
    }
  }
}

/// Posts nothing and remembers what it was asked to: the fake composition's poster and the tests'.
actor RecordingAskNotificationPoster: AskNotificationPoster {
  struct PostFailure: Error {}

  private(set) var posted: [MacAskNotification] = []
  /// What Notification Center would still show.
  private(set) var delivered: [MacAskNotification] = []
  private(set) var notices: [(notice: MacAskNotice, askID: String)] = []
  private var current: NotificationPermission
  private var failures = 0

  init(permission: NotificationPermission = .allowed) {
    current = permission
  }

  func permission() -> NotificationPermission { current }

  func post(_ notification: MacAskNotification) throws {
    if failures > 0 {
      failures -= 1
      throw PostFailure()
    }
    posted.append(notification)
    delivered.removeAll { $0.askID == notification.askID }
    delivered.append(notification)
  }

  func shownAskIDs() -> [String] { delivered.map(\.askID) }

  func withdraw(askID: String) { delivered.removeAll { $0.askID == askID } }

  func postNotice(_ notice: MacAskNotice, askID: String, connectionID: String) {
    notices.append((notice, askID))
  }

  func setPermission(_ permission: NotificationPermission) { current = permission }

  /// The next `count` posts throw.
  func failNextPosts(_ count: Int) { failures = count }
}
