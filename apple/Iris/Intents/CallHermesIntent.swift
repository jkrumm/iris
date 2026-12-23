import AppIntents

/// What the Hermes-anrufen intent reaches in the app: the composition root registers it (the intent file is compiled into the
/// widget extension too, which has none).
@MainActor
protocol CallIntentHandler: AnyObject {
  /// Starts a call that opens a new conversation and shows its screen. A refusal (a recording runs, no server) is shown in the app.
  func startCallFromIntent() async throws
}

@MainActor
enum CallIntents {
  static var handler: (any CallIntentHandler)?

  /// The handler, waiting a moment for it: an intent that launches the app cold is performed while the composition root is still
  /// being built.
  static func readyHandler(timeout: Duration = .seconds(3)) async throws -> (any CallIntentHandler)? {
    try Task.checkCancellation()
    let deadline = ContinuousClock.now + timeout
    while handler == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    try Task.checkCancellation()
    return handler
  }
}

enum CallIntentError: Error, CustomLocalizedStringResourceConvertible {
  case appNotReady
  case notStarted
  case notAvailable

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .appNotReady: "Iris is not ready to call yet."
    case .notStarted: "Iris could not start the call. The app says why."
    case .notAvailable: "Calls are not available yet."
    }
  }
}

/// Calls Hermes: Siri, the Action button and the Shortcuts app run it. It opens the app, where the call starts as from the round
/// button of the record row, so the system call screen, the microphone and the audio session all begin in the foreground.
struct CallHermesIntent: AppIntent {
  static let title: LocalizedStringResource = "Call Hermes"
  static let description = IntentDescription("Start a voice call with Hermes.")
  static let openAppWhenRun = true

  @MainActor
  func perform() async throws -> some IntentResult {
    try await IntentEvents.run(self, named: "CallHermesIntent", handlerPresent: CallIntents.handler != nil) {
      guard let handler = try await CallIntents.readyHandler() else { throw CallIntentError.appNotReady }
      try await handler.startCallFromIntent()
    }
    return .result()
  }
}
