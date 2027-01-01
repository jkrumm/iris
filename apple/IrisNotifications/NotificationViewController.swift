import IrisCore
import IrisUI
import SwiftUI
import UIKit
import UserNotifications
import UserNotificationsUI

/// What the card shows: a memo's push alert has the kind chip as its title and the headline as its body; a question has the sender and
/// the question, and the ask itself once it was fetched.
@Observable
final class NotificationCardModel {
  var kind = ""
  var headline = ""
  var ask: AskNotificationContent?
  var isKeychainUnreadable = false
}

final class NotificationViewController: UIViewController, UNNotificationContentExtension {
  private let model = NotificationCardModel()
  private var host: UIHostingController<NotificationCard>?
  private var fetch: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    let host = UIHostingController(rootView: NotificationCard(model: model))
    host.view.backgroundColor = .clear
    host.view.translatesAutoresizingMaskIntoConstraints = false
    addChild(host)
    view.addSubview(host.view)
    NSLayoutConstraint.activate([
      host.view.topAnchor.constraint(equalTo: view.topAnchor),
      host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    host.didMove(toParent: self)
    self.host = host
  }

  func didReceive(_ notification: UNNotification) {
    let content = notification.request.content
    guard content.categoryIdentifier == AskNotification.category,
      let ask = AskNotificationContent(title: content.title, body: content.body, userInfo: content.userInfo)
    else {
      model.kind = content.title
      model.headline = content.body
      return
    }
    let saved = SavedConnection.read(KeychainCredentialStore())
    model.isKeychainUnreadable = saved.isUnreadable
    show(ask)
    // The push has the question and the options; the context, the details and the fallback come from the server. The card is
    // complete without them, so a slow or failed fetch only leaves them out.
    fetch?.cancel()
    fetch = Task { [weak self] in
      guard let credentials = saved.credentials, let fresh = await Self.fetched(ask, with: credentials) else { return }
      self?.show(fresh)
    }
  }

  private func show(_ ask: AskNotificationContent) {
    model.ask = ask
    extensionContext?.notificationActions = Self.actions(for: ask)
    resize()
  }

  /// The card's own height: the system reads `preferredContentSize` and otherwise keeps the ratio of the Info.plist.
  private func resize() {
    guard let host, view.bounds.width > 0 else { return }
    let fitting = host.sizeThatFits(in: CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude))
    preferredContentSize = CGSize(width: view.bounds.width, height: fitting.height)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    resize()
  }

  /// The ask as the server has it; `nil` offline or when the ask is gone.
  private static func fetched(
    _ ask: AskNotificationContent, with credentials: ConnectionCredentials
  ) async -> AskNotificationContent? {
    let client = URLSessionAPIClient(baseURL: credentials.serverURL, bearerToken: credentials.token)
    guard let fresh = try? await client.ask(id: ask.askID) else { return nil }
    var enriched = ask
    enriched.enrich(with: fresh)
    return enriched == ask ? nil : enriched
  }

  /// The ask's own options (up to four) as buttons, then the text input and the voice entry. A destructive option is red and needs
  /// the phone unlocked.
  private static func actions(for ask: AskNotificationContent) -> [UNNotificationAction] {
    ask.buttons.map { button in
      switch button.kind {
      case .option(_, let label, let destructive):
        return UNNotificationAction(
          identifier: button.identifier, title: label,
          options: destructive ? [.destructive, .authenticationRequired] : [])
      case .reply:
        return UNTextInputNotificationAction(
          identifier: button.identifier, title: AskNotificationText.answerTitle, options: [],
          textInputButtonTitle: AskNotificationText.sendTitle,
          textInputPlaceholder: AskNotificationText.answerPlaceholder)
      case .voice:
        return UNNotificationAction(
          identifier: button.identifier, title: AskNotificationText.voiceTitle, options: [.foreground])
      }
    }
  }
}

private struct NotificationCard: View {
  let model: NotificationCardModel

  var body: some View {
    if let ask = model.ask {
      VStack(alignment: .leading, spacing: 0) {
        AskNotificationCard(content: ask)
        if model.isKeychainUnreadable {
          KeychainUnreadableLine().padding([.horizontal, .bottom], Theme.Spacing.lg)
        }
      }
    } else {
      VStack(alignment: .leading, spacing: Theme.Spacing.md) {
        Text(model.headline)
          .themeFont(.title3, weight: .bold)
          .foregroundStyle(Theme.Ink.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !model.kind.isEmpty {
          LabelChip(label: model.kind)
        }
      }
      .padding(Theme.Spacing.lg)
    }
  }
}
