import AppIntents

/// How a question asked in words ended, as far as the shortcut waits for it.
enum IntentAnswer: Equatable, Sendable {
  case answer(String)
  /// The server has the question and is still on it.
  case working
  /// The question waits in the outbox of this device.
  case saved

  /// What Siri speaks and the shortcut hands on.
  var text: String {
    switch self {
    case .answer(let text): text
    case .working:
      String(
        localized: "Iris is working on it. You get a notification.",
        comment: "Siri and Shortcuts: the answer takes longer than the shortcut waits")
    case .saved:
      String(
        localized: "Saved. Iris sends it when you are online.",
        comment: "Siri and Shortcuts: the question waits in the outbox")
    }
  }
}

/// What the Ask intent calls into: the composition root registers it (the intent file is compiled into the widget extension too,
/// which has none).
@MainActor
protocol AskIntentHandler: AnyObject {
  /// Sends `text` to Hermes as one memo and waits a moment for its answer. Cancelling ends the waiting, never the memo.
  func ask(_ text: String) async throws -> IntentAnswer
}

@MainActor
enum AskIntents {
  static var handler: (any AskIntentHandler)?
}

/// Waits a moment for a handler: an intent that launches the app cold is performed while the composition root is still being built.
/// `nil` when it never shows up. Throws `CancellationError` as soon as the intent is cancelled.
@MainActor
enum IntentHandlerWait {
  static func ready<Handler>(timeout: Duration = .seconds(3), _ handler: () -> Handler?) async throws -> Handler? {
    try Task.checkCancellation()
    let deadline = ContinuousClock.now + timeout
    while handler() == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    try Task.checkCancellation()
    return handler()
  }
}

nonisolated enum AskIntentError: Error, CustomLocalizedStringResourceConvertible {
  case appNotReady
  case notConfigured
  case keychainUnreadable
  case empty
  case tooLong
  /// The outbox did not take the question, or the server refused it for good.
  case notSent
  /// The memo ended without an answer.
  case noAnswer

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .appNotReady: "Iris is not ready yet. Try again in a moment."
    case .notConfigured: "Connect Iris to your server in Settings first."
    case .keychainUnreadable: "The Keychain cannot be read."
    case .empty: "There is no question to send."
    case .tooLong: "The question is too long. Iris takes up to 20,000 characters."
    case .notSent: "Iris could not send the question."
    case .noAnswer: "Iris has no answer to that. The app shows what happened."
    }
  }
}

/// Asks Hermes in words, from Siri, Spotlight or a shortcut, and gives the short answer back as text. The device has to be unlocked:
/// the default policy runs on a locked phone and would read an answer aloud to anyone.
struct AskIrisIntent: AppIntent {
  static let title: LocalizedStringResource = "Ask Iris"
  static let description = IntentDescription("Ask Iris a question and get the short answer as text.")
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Question", requestValueDialog: "What do you want to ask?")
  var text: String

  init() {}

  init(text: String) {
    self.text = text
  }

  @MainActor
  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    let text = text
    let answer = try await IntentEvents.run(
      self, named: "AskIrisIntent", handlerPresent: AskIntents.handler != nil
    ) {
      guard let handler = try await IntentHandlerWait.ready({ AskIntents.handler }) else {
        throw AskIntentError.appNotReady
      }
      return try await handler.ask(text)
    }
    return .result(value: answer.text, dialog: "\(answer.text)")
  }
}
