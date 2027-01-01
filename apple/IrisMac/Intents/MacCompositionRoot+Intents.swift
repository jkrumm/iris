import Foundation
import IrisCore

extension MacCompositionRoot: MacIntentHandler {
  /// Registers the handler and the intents' device records. At launch: an intent that started the app waits for it.
  func installIntents() {
    IntentEvents.sink = DeviceLogIntentSink(log: log)
    MacIntents.handler = self
  }

  func askFromIntent(_ text: String) throws {
    try requireIntentConnection()
    // Quoted under a draft, as the Services menu does it; a blank text only opens the panel.
    if !askPanel.open(adding: text) { askPanel.open() }
  }

  func startMemoFromIntent() async throws -> MacMemoStart {
    try requireIntentConnection()
    switch recording.phase {
    case .starting, .recording, .stopping: return .alreadyRunning
    case .idle, .failed: break
    }
    recording.start(mode: .hermes, threadID: nil)
    await recording.settled()
    guard recording.isRecording else { throw MacIntentError.notStarted }
    return .started
  }

  func chats() async throws -> [ChatEntity] {
    try requireIntentConnection()
    // A cold start has no rows yet.
    if history.listedMemos.isEmpty { await history.load(joins: true) }
    return history.listedMemos.filter(\.isConversation)
      .map { ChatEntity(id: $0.rowID, title: $0.listHeadline) }
  }

  func chats(ids: [String]) async throws -> [ChatEntity] {
    let listed = try await chats()
    var found: [ChatEntity] = []
    for id in ids {
      if let known = listed.first(where: { $0.id == id }) {
        found.append(known)
      } else if let memo = try await chatMemo(id: id) {
        found.append(ChatEntity(id: id, title: memo.listHeadline))
      }
    }
    return found
  }

  /// A chat that is not loaded is asked of the server first: the window would open on nothing, and the shortcut has to say so.
  func openChat(id: String) async throws {
    try requireIntentConnection()
    if !history.listedMemos.contains(where: { $0.rowID == id }) {
      guard try await chatMemo(id: id) != nil else { throw MacIntentError.gone }
    }
    router.open(.conversation(ConversationLink(memoID: id)), source: "intent")
  }

  /// Without a connection the intent says so, and onboarding opens when nothing is saved.
  private func requireIntentConnection() throws {
    retryConnection()
    guard !isKeychainUnreadable else { throw MacIntentError.keychainUnreadable }
    guard isConfigured, !needsOnboarding else {
      showOnboarding(source: "intent")
      throw MacIntentError.notConfigured
    }
  }

  /// The memo a conversation is opened by; nil when the server does not have it.
  private func chatMemo(id: String) async throws -> Memo? {
    do {
      let memo = try await fetchMemo(id: id)
      return memo.isDeleted ? nil : memo
    } catch APIError.server(status: 404, body: _) {
      return nil
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw MacIntentError.notLoaded
    }
  }
}
