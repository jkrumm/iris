import AppIntents
import Foundation

/// How a Start Memo ended.
enum MacMemoStart: Equatable, Sendable {
  case started
  /// A take was already running; it is left alone.
  case alreadyRunning

  /// What the Shortcuts app says.
  var message: LocalizedStringResource {
    switch self {
    case .started: "Recording started."
    case .alreadyRunning: "A recording is already running."
    }
  }
}

/// What the Mac's intents call into (`MacCompositionRoot`, registered at launch). Every method throws a readable
/// ``MacIntentError``.
@MainActor
protocol MacIntentHandler: AnyObject {
  /// Opens the ask panel with `text` in its field. Never sends.
  func askFromIntent(_ text: String) throws
  /// Starts a Hermes take, unless one runs.
  func startMemoFromIntent() async throws -> MacMemoStart
  /// The loaded conversations, newest first.
  func chats() async throws -> [ChatEntity]
  /// The conversations of `ids` that still exist.
  func chats(ids: [String]) async throws -> [ChatEntity]
  /// Shows the conversation in the main window.
  func openChat(id: String) async throws
}

@MainActor
enum MacIntents {
  static var handler: (any MacIntentHandler)?

  /// The handler, waiting a moment for it: an intent that launches the app cold is performed while the composition root is
  /// still being built.
  static func readyHandler(timeout: Duration = .seconds(3)) async throws -> any MacIntentHandler {
    guard let ready = try await IntentHandlerWait.ready(timeout: timeout, { Self.handler }) else {
      throw MacIntentError.appNotReady
    }
    return ready
  }

  /// Runs `body` as the named intent against the handler, waiting for it inside the record, so a run whose root never shows
  /// up is on the device log too.
  static func run<Result>(
    _ intent: some AppIntent, named name: String, _ body: (any MacIntentHandler) async throws -> Result
  ) async throws -> Result {
    try await IntentEvents.run(intent, named: name, handlerPresent: handler != nil) {
      try await body(try await readyHandler())
    }
  }
}

nonisolated enum MacIntentError: Error, CustomLocalizedStringResourceConvertible {
  case appNotReady
  case notConfigured
  case keychainUnreadable
  case notStarted
  case gone
  case notLoaded

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .appNotReady: "Iris is not ready yet. Try again in a moment."
    case .notConfigured: "Connect Iris to your server in Settings first."
    case .keychainUnreadable: "The Keychain cannot be read."
    case .notStarted: "Iris could not start the recording. The app says why."
    case .gone: "That chat is gone."
    case .notLoaded: "Could not load the chat."
    }
  }
}

/// A conversation as the Shortcuts app names it. Not an `IndexedEntity`: titles stay out of Spotlight.
nonisolated struct ChatEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Chat")
  static let defaultQuery = ChatQuery()

  /// The row's key in History: the conversation's first memo, which stays the same when a reply arrives.
  let id: String
  let title: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)")
  }

  /// Every word of `search` is in the title, whatever its case or accents.
  func matches(_ search: String) -> Bool {
    search.split(whereSeparator: \.isWhitespace).allSatisfy { title.localizedStandardContains($0) }
  }
}

nonisolated struct ChatQuery: EntityStringQuery {
  static let suggestionLimit = 20

  @MainActor
  func entities(for identifiers: [String]) async throws -> [ChatEntity] {
    try await MacIntents.readyHandler().chats(ids: identifiers)
  }

  @MainActor
  func entities(matching string: String) async throws -> [ChatEntity] {
    try await MacIntents.readyHandler().chats().filter { $0.matches(string) }
  }

  @MainActor
  func suggestedEntities() async throws -> [ChatEntity] {
    Array(try await MacIntents.readyHandler().chats().prefix(Self.suggestionLimit))
  }
}

/// Puts a question into the ask panel. The Mac never sends it by itself.
struct AskIrisMacIntent: AppIntent {
  static let title: LocalizedStringResource = "Ask Iris"
  static let description = IntentDescription("Open the ask panel with your text. Nothing is sent until you send it.")

  @Parameter(title: "Text", requestValueDialog: "What do you want to ask?")
  var text: String

  init() {}

  init(text: String) {
    self.text = text
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let text = text
    try await MacIntents.run(self, named: "AskIrisMacIntent") { try $0.askFromIntent(text) }
    return .result()
  }
}

struct StartMemoMacIntent: AppIntent {
  static let title: LocalizedStringResource = "Start Memo"
  static let description = IntentDescription("Start a voice memo.")

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let start = try await MacIntents.run(self, named: "StartMemoMacIntent") { try await $0.startMemoFromIntent() }
    return .result(dialog: IntentDialog(start.message))
  }
}

struct OpenChatMacIntent: OpenIntent {
  static let title: LocalizedStringResource = "Open Chat"
  static let description = IntentDescription("Open a chat in Iris.")

  @Parameter(title: "Chat", requestValueDialog: "Which chat?")
  var target: ChatEntity

  init() {}

  init(target: ChatEntity) {
    self.target = target
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let id = target.id
    try await MacIntents.run(self, named: "OpenChatMacIntent") { try await $0.openChat(id: id) }
    return .result()
  }
}
