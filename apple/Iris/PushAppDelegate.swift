import IrisCapture
import IrisCore
import IrisUI
import UIKit
import UserNotifications

/// The APNs environment this build's tokens belong to. Xcode development builds (Debug, installed from the mini) talk to the
/// sandbox host; a TestFlight or App Store build (Release) talks to production (Wave 22).
nonisolated enum PushEnvironment {
  static var current: APNsEnvironment {
    #if DEBUG
      .sandbox
    #else
      .production
    #endif
  }
}

/// UIKit and UserNotifications behind ``PushSystem``.
final class UIKitPushSystem: PushSystem {
  private var center: UNUserNotificationCenter { .current() }

  func authorizationStatus() async -> UNAuthorizationStatus {
    await center.notificationSettings().authorizationStatus
  }

  func requestAuthorization() async -> Bool {
    (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
  }

  /// `MEMO_DONE` is what the notification content extension (`IrisNotifications`) declares; the server sends it with the result alert.
  /// Its actions all start the app (a notification action cannot run an `AppIntent` on its own): Reply and Reply by voice open the
  /// conversation, Play speaks the reply (``NotificationRoute``).
  func registerCategories() {
    let actions = [
      UNNotificationAction(
        identifier: NotificationRoute.replyAction,
        title: String(localized: "Reply", comment: "Notification action: reply to the memo by typing"),
        options: [.foreground]),
      UNNotificationAction(
        identifier: NotificationRoute.replyByVoiceAction,
        title: String(localized: "Reply by voice", comment: "Notification action: reply to the memo by voice"),
        options: [.foreground]),
      UNNotificationAction(
        identifier: NotificationRoute.playAction,
        title: String(localized: "Play", comment: "Notification action: speak the memo's reply"),
        options: [.foreground]),
    ]
    // `ASK` carries the two actions every ask can have. The option buttons are set per notification by the content extension
    // (`IrisNotifications`), because the options are the ask's own; `AskNotificationContent.buttons` builds all of them.
    let askActions: [UNNotificationAction] = [
      UNTextInputNotificationAction(
        identifier: AskNotification.replyAction, title: AskNotificationText.answerTitle, options: [],
        textInputButtonTitle: AskNotificationText.sendTitle,
        textInputPlaceholder: AskNotificationText.answerPlaceholder),
      UNNotificationAction(
        identifier: AskNotification.voiceAction, title: AskNotificationText.voiceTitle, options: [.foreground]),
    ]
    center.setNotificationCategories([
      UNNotificationCategory(
        identifier: NotificationRoute.category, actions: actions, intentIdentifiers: [], options: []),
      UNNotificationCategory(
        identifier: AskNotification.category, actions: askActions, intentIdentifiers: [], options: []),
    ])
  }

  func registerForRemoteNotifications() {
    UIApplication.shared.registerForRemoteNotifications()
  }
}

extension PushRegistrar {
  /// The app's registrar. It reads the saved connection itself, so it needs nothing from the composition root; on fakes
  /// (`-IrisFakeCapture`: UI tests, `make run-sim`) there is no target and nothing is asked or sent.
  static let shared = PushRegistrar(
    system: UIKitPushSystem(), environment: PushEnvironment.current,
    target: {
      // Unreadable is no target like none: nothing is sent and the registration the server has stays as it is.
      guard !FakeCapture.isRequested(), let credentials = SavedConnection.read(KeychainCredentialStore()).credentials
      else { return nil }
      return PushTarget(
        serverKey: credentials.serverKey, tokenKey: credentials.tokenKey,
        client: URLSessionAPIClient(baseURL: credentials.serverURL, bearerToken: credentials.token))
    })
}

/// Forwards the APNs callbacks, which only an app delegate receives, to ``PushRegistrar/shared``, and is the notification
/// center's delegate: a tap or an action of a `MEMO_DONE` notification becomes a ``NotificationRoute``, and a notification
/// that arrives in the foreground is shown unless it belongs to the conversation on screen. The delegate is set before the
/// launch finishes, so a tap that cold-launches the app is delivered; the routes wait here until the root attaches.
final class PushAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  private var router: ConversationRouter?
  private var presence: ConversationPresence?
  private var play: ((String) async throws -> Void)?
  private var waiting: [NotificationRoute] = []
  /// Posts the answer of a notification button. It needs neither the router nor the root, so a button works on a cold start with no
  /// window.
  var askAnswerer = AskNotificationAnswerer.live()

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    // With scenes the state here reads background on every launch; one turn of the main loop later a launch on screen has left
    // it (measured on the iOS 27 simulator).
    DispatchQueue.main.async {
      if application.applicationState == .background { LaunchTiming.shared.backgroundLaunch() }
    }
    return true
  }

  /// The composition root is up: routes that arrived before it are handled now. `play` speaks the reply of a memo.
  func attach(
    router: ConversationRouter, presence: ConversationPresence, play: @escaping (String) async throws -> Void
  ) {
    self.router = router
    self.presence = presence
    self.play = play
    let early = waiting
    waiting = []
    early.forEach(handle)
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Task { await PushRegistrar.shared.didRegister(deviceToken: deviceToken) }
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
    PushRegistrar.shared.didFail(error)
  }

  // MARK: UNUserNotificationCenterDelegate

  // Main actor on purpose: a nonisolated async delegate method ran the system's completion handler on a cooperative-pool
  // thread, which UIKit aborts on (Issue 211, the 17:32 crash in the device checklist).
  @MainActor
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let route = NotificationRoute.route(
      actionIdentifier: response.actionIdentifier, userText: (response as? UNTextInputNotificationResponse)?.userText,
      userInfo: response.notification.request.content.userInfo)
    guard let route else { return }
    await receive(route)
  }

  /// What a tap or a button asks. An answer is posted right here (the system keeps the app alive until this returns); the rest waits
  /// for the root when it is not attached yet (a cold start).
  @MainActor
  func receive(_ route: NotificationRoute) async {
    guard case .answerAsk(let askID, let choice, let destructive) = route else {
      handle(route)
      return
    }
    let result = await askAnswerer.answer(askID: askID, choice: choice, destructive: destructive)
    DeviceLog.shared.event("ui.route", ["ask": "answer", "result": .string(String(describing: result))])
    // A destructive answer on a locked phone is not sent: the ask opens, where it asks again.
    if result == .needsUnlock { handle(.openAsk(askID: askID, voice: false)) }
  }

  /// The silent push of an ask that is no longer open: its banner goes, on this device and every other one.
  func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
  ) async -> UIBackgroundFetchResult {
    guard let askID = AskNotification.closedAskID(in: userInfo) else { return .noData }
    let center = UNUserNotificationCenter.current()
    let delivered = await center.deliveredNotifications().map {
      (identifier: $0.request.identifier, userInfo: $0.request.content.userInfo)
    }
    center.removeDeliveredNotifications(
      withIdentifiers: AskNotification.deliveredIdentifiers(closing: askID, among: delivered) + ["ask-notice.\(askID)"])
    return .newData
  }

  @MainActor
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let onScreen = presence?.current
    return NotificationRoute.presentationOptions(
      for: notification.request.content.userInfo, onScreenThreadID: onScreen?.threadID,
      onScreenMemoIDs: onScreen?.memoIDs ?? [])
  }

  /// The routes that arrived before the root attached.
  var waitingCount: Int { waiting.count }

  func handle(_ route: NotificationRoute) {
    guard let router, let play else {
      waiting.append(route)
      return
    }
    switch route {
    case .answerAsk:
      // Answered by `receive`, never queued.
      break
    case .openAsk(let askID, let voice):
      router.openAsk(askID, voice: voice)
    case .open(let link):
      router.open(link)
    case .play(let memoID):
      Task {
        do {
          try await play(memoID)
        } catch {
          // Nothing to speak (or the player is busy): the conversation is the useful place to land.
          DeviceLog.shared.event("ui.route", ["memo": .string(memoID), "action": "play", "fallback": "open"])
          router.open(ConversationLink(memoID: memoID))
        }
      }
    }
  }
}
