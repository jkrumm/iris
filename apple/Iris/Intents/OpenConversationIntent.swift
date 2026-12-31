import AppIntents
import Foundation

/// What the conversation picker and the Open intent call into: the composition root registers it (the intent file is compiled into
/// the widget extension too, which has none).
@MainActor
protocol ConversationIntentHandler: AnyObject {
  /// The loaded conversations, newest first; a fresh start reads one page.
  func conversations() async throws -> [ConversationEntity]
  /// The conversations of `ids` that still exist.
  func conversations(ids: [String]) async throws -> [ConversationEntity]
  /// Shows the conversation. Throws ``ConversationIntentError/gone`` when it was deleted.
  func openConversation(id: String) async throws
}

@MainActor
enum ConversationIntents {
  static var handler: (any ConversationIntentHandler)?

  static func readyHandler() async throws -> any ConversationIntentHandler {
    guard let ready = try await IntentHandlerWait.ready({ Self.handler }) else {
      throw ConversationIntentError.appNotReady
    }
    return ready
  }
}

nonisolated enum ConversationIntentError: Error, CustomLocalizedStringResourceConvertible {
  case appNotReady
  case notConfigured
  case keychainUnreadable
  case gone
  case notLoaded

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .appNotReady: "Iris is not ready yet. Try again in a moment."
    case .notConfigured: "Connect Iris to your server in Settings first."
    case .keychainUnreadable: "The Keychain cannot be read."
    case .gone: "That conversation is gone."
    case .notLoaded: "Could not load the conversation"
    }
  }
}

/// A conversation as Siri and the Shortcuts app name it. Not an `IndexedEntity`: titles stay out of Spotlight.
nonisolated struct ConversationEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Conversation")
  static let defaultQuery = ConversationQuery()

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

nonisolated struct ConversationQuery: EntityStringQuery {
  static let suggestionLimit = 20

  @MainActor
  func entities(for identifiers: [String]) async throws -> [ConversationEntity] {
    try await ConversationIntents.readyHandler().conversations(ids: identifiers)
  }

  @MainActor
  func entities(matching string: String) async throws -> [ConversationEntity] {
    try await ConversationIntents.readyHandler().conversations().filter { $0.matches(string) }
  }

  @MainActor
  func suggestedEntities() async throws -> [ConversationEntity] {
    Array(try await ConversationIntents.readyHandler().conversations().prefix(Self.suggestionLimit))
  }
}

/// Opens a conversation picked by its title. An `OpenIntent` brings the app to the front, which needs the device unlocked.
struct OpenConversationIntent: OpenIntent {
  static let title: LocalizedStringResource = "Open conversation"
  static let description = IntentDescription("Open a conversation in Iris.")
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Conversation", requestValueDialog: "Which conversation?")
  var target: ConversationEntity

  init() {}

  init(target: ConversationEntity) {
    self.target = target
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    let id = target.id
    try await IntentEvents.run(
      self, named: "OpenConversationIntent", handlerPresent: ConversationIntents.handler != nil
    ) {
      try await ConversationIntents.readyHandler().openConversation(id: id)
    }
    return .result()
  }
}
