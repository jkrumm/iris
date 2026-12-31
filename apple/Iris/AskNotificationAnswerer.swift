import IrisCapture
import IrisCore
import UIKit
import UserNotifications
import os

/// What the owner is told after an answer from a notification button, as a local notification: the answer was not sent, was not
/// needed or was not accepted.
nonisolated enum AskNotice: Equatable {
  /// There was no connection: the answer is kept and goes out when the server answers again.
  case notSent
  /// The ask was answered (or closed) first.
  case alreadyAnswered
  /// The server refused the answer.
  case notAccepted
  /// No server is set up on this device.
  case notConnected
  /// The saved connection could not be read from the Keychain.
  case unreadable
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
    case .notConnected, .unreadable:
      String(localized: "Answer not sent", comment: "Notice after an answer from a notification: no server is set up")
    case .notSaved:
      String(
        localized: "Could not save your answer. Try again.",
        comment: "An answer to a question was neither sent nor kept on this device")
    }
  }

  var body: String {
    switch self {
    case .notSent:
      String(
        localized: "Iris sends it when you next open it and the server can be reached.",
        comment: "Body of the notice: the answer is kept")
    case .alreadyAnswered:
      String(
        localized: "Another device or a deadline was first. Tap to see it.",
        comment: "Body of the notice: the question was closed first")
    case .notAccepted, .notSaved, .unreadable:
      String(localized: "Tap to answer in the app.", comment: "Body of the notice: the server refused the answer")
    case .notConnected:
      String(
        localized: "Connect Iris to a server in Settings first.", comment: "Body of the notice: no server is set up")
    }
  }
}

/// Posts the answer of a notification button. It runs in whatever process the system started for the action (a cold start with no
/// window), so it reads the saved connection itself and needs nothing from the composition root. The answer is stored before it is
/// sent and is removed only when the server settles it, so a lost connection never loses it (``AskAnswerDelivery``); one that can
/// be neither stored nor sent says so in a notice.
struct AskNotificationAnswerer {
  enum Result: Equatable {
    /// The server took the answer.
    case sent
    /// No connection: the answer is kept and a notice says so.
    case kept
    /// The ask was closed before the answer arrived.
    case alreadyAnswered
    /// The server refused it.
    case refused
    /// A destructive option asked while the phone is locked: nothing was sent, the app opens the ask.
    case needsUnlock
    /// No server is set up.
    case notConnected
    /// The Keychain cannot be read, so the answer's server is unknown: it is not stored.
    case unreadable
    /// Neither the server nor this device has the answer, and a notice says so.
    case notSaved
  }

  /// The API of the saved connection; `nil` without one, and it throws while the Keychain cannot be read.
  let client: () throws -> (any APIClient)?
  let store: any PendingAskAnswerStore
  /// Whether the phone is unlocked: a destructive option is never posted from a locked one, whatever the button asked.
  let isUnlocked: () -> Bool
  let notify: (_ notice: AskNotice, _ askID: String) async -> Void

  func answer(askID: String, choice: AskChoice, destructive: Bool) async -> Result {
    if destructive, !isUnlocked() { return .needsUnlock }
    let connected: (any APIClient)?
    do {
      connected = try client()
    } catch {
      await notify(.unreadable, askID)
      return .unreadable
    }
    guard let api = connected else {
      await notify(.notConnected, askID)
      return .notConnected
    }
    let pending = PendingAskAnswer(askID: askID, choice: choice, createdAt: Date())
    switch await AskAnswerDelivery.submit(pending, api: api, store: store) {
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

extension AskNotificationAnswerer {
  /// The answerer of the running app: the saved connection, the one answer file the Agents tab reads, the lock state of the
  /// phone and a local notification as the notice.
  static func live() -> AskNotificationAnswerer {
    AskNotificationAnswerer(
      client: {
        guard !FakeCapture.isRequested(), let credentials = try KeychainCredentialStore().read() else { return nil }
        return URLSessionAPIClient(baseURL: credentials.serverURL, bearerToken: credentials.token)
      },
      store: AskAnswerStorage.store(), isUnlocked: { UIApplication.shared.isProtectedDataAvailable },
      notify: { notice, askID in await AskNoticeCenter.post(notice, askID: askID) })
  }
}

/// The one file of unsent answers, read by the Agents tab and written by a notification button, through one store instance (two
/// instances of the file store would each cache the file and overwrite the other's answer).
nonisolated enum AskAnswerStorage {
  private static let file = FilePendingAskAnswerStore(
    url: URL.applicationSupportDirectory.appending(path: "Iris/ask-answers.json", directoryHint: .notDirectory),
    onProblem: { DeviceLog.shared.storeProblem($0, $1) })

  /// The saved connection's answers; none stored while no server is set up.
  static func store(serverKey: (@Sendable () -> String?)? = nil) -> any PendingAskAnswerStore {
    ServerBoundAskAnswerStore(
      file, serverKey: serverKey ?? { SavedConnection.read(KeychainCredentialStore()).credentials?.serverKey })
  }
}

enum AskNoticeCenter {
  private static let logger = Logger(subsystem: "com.jkrumm.iris", category: "ask-notice")

  /// A local notification under the id `ask-notice.<ask id>`: a second notice for the same ask replaces the first. A tap opens the ask.
  static func post(_ notice: AskNotice, askID: String) async {
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.sound = .default
    content.threadIdentifier = "asks"
    content.userInfo = [AskNotification.noticeKey: askID]
    let request = UNNotificationRequest(identifier: "ask-notice.\(askID)", content: content, trigger: nil)
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      logger.error("notice not posted: \(String(describing: error), privacy: .public)")
    }
  }
}
