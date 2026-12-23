import Foundation
import IrisCapture
import IrisCore
import Synchronization

/// The `APIClient` every model holds in production: it forwards to the `URLSessionAPIClient` for the saved
/// connection, and swaps it when the connection changes, so no model has to be rebuilt. With no connection it throws
/// `APIError.unauthorized` (no token), which the app avoids by not loading until the connection exists.
///
/// A call made for the outbox carries the server its item belongs to (`OutboxTransfer.serverKey`); the client compares it with
/// the connection it holds at the moment it picks its target, in the same step the swap takes, and throws
/// `WrongServerError` instead of sending to another server.
nonisolated final class ReconfigurableAPIClient: APIClient {
  private struct Target {
    let key: String
    let client: any APIClient
  }

  private let target = Mutex<Target?>(nil)
  private let makeClient: @Sendable (ConnectionCredentials) -> any APIClient

  init(
    credentials: ConnectionCredentials?,
    makeClient: @escaping @Sendable (ConnectionCredentials) -> any APIClient = {
      URLSessionAPIClient(baseURL: $0.serverURL, bearerToken: $0.token)
    }
  ) {
    self.makeClient = makeClient
    reconfigure(credentials)
  }

  func reconfigure(_ credentials: ConnectionCredentials?) {
    let next = credentials.map { Target(key: $0.serverKey, client: makeClient($0)) }
    target.withLock { $0 = next }
  }

  /// The key of the server calls go to now (``ConnectionCredentials/serverKey``); `nil` without a connection.
  var serverKey: String? { target.withLock { $0?.key } }

  private func current() throws -> any APIClient {
    let held = target.withLock { $0 }
    if let expected = OutboxTransfer.serverKey, held?.key != expected { throw WrongServerError() }
    guard let held else { throw APIError.unauthorized }
    return held.client
  }

  func health() async throws -> Health { try await current().health() }
  func whoami() async throws -> Whoami { try await current().whoami() }
  func createMemo(_ request: CreateMemoRequest) async throws -> Memo { try await current().createMemo(request) }
  func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo {
    try await current().createTextMemo(request)
  }
  func uploadSegment(memoID: String, index: Int, data: Data) async throws {
    try await current().uploadSegment(memoID: memoID, index: index, data: data)
  }
  func uploadImage(data: Data, contentType: String) async throws -> UploadedImage {
    try await current().uploadImage(data: data, contentType: contentType)
  }
  func completeMemo(id: String, request: CompleteMemoRequest) async throws -> Memo {
    try await current().completeMemo(id: id, request: request)
  }
  func retryMemo(id: String, request: RetryMemoRequest) async throws -> Memo {
    try await current().retryMemo(id: id, request: request)
  }
  func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope) async throws -> Memo {
    try await current().setFlags(id: id, done: done, favorite: favorite, archived: archived, scope: scope)
  }
  func deleteMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await current().deleteMemo(id: id, scope: scope)
  }
  func restoreMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await current().restoreMemo(id: id, scope: scope)
  }
  func listMemos(_ query: ListMemosQuery) async throws -> MemoPage { try await current().listMemos(query) }
  func memo(id: String) async throws -> MemoDetail { try await current().memo(id: id) }
  func listThreads(_ query: ListThreadsQuery) async throws -> ThreadPage { try await current().listThreads(query) }
  func thread(id: String) async throws -> ThreadDetail { try await current().thread(id: id) }
  func markThreadRead(id: String) async throws -> MemoThread { try await current().markThreadRead(id: id) }
  func result(id: String, query: MemoResultQuery) async throws -> MemoResult {
    try await current().result(id: id, query: query)
  }
  func registerDevice(_ request: RegisterDeviceRequest) async throws -> RegisterDeviceResponse {
    try await current().registerDevice(request)
  }
  func setPresence(_ request: PresenceRequest) async throws { try await current().setPresence(request) }
  func setActivityToken(memoID: String, request: ActivityTokenRequest) async throws {
    try await current().setActivityToken(memoID: memoID, request: request)
  }
  func stats(_ query: StatsQuery) async throws -> Stats { try await current().stats(query) }
  func asks(_ query: ListAsksQuery) async throws -> AskList { try await current().asks(query) }
  func ask(id: String) async throws -> Ask { try await current().ask(id: id) }
  func answerAsk(id: String, request: AnswerAskRequest) async throws -> Ask {
    try await current().answerAsk(id: id, request: request)
  }
  func pins() async throws -> PinList { try await current().pins() }
  func artifacts(_ query: ListArtifactsQuery) async throws -> ArtifactList { try await current().artifacts(query) }
  func pin(key: String) async throws -> Pin { try await current().pin(key: key) }
  func presets() async throws -> PresetList { try await current().presets() }
  func topics() async throws -> TopicList { try await current().topics() }
  func createTopic(_ request: CreateTopicRequest) async throws -> Topic { try await current().createTopic(request) }
  func updateTopic(id: String, request: UpdateTopicRequest) async throws -> Topic {
    try await current().updateTopic(id: id, request: request)
  }
  func deleteTopic(id: String) async throws { try await current().deleteTopic(id: id) }
  func fileMemo(id: String, inTopic topicID: String) async throws {
    try await current().fileMemo(id: id, inTopic: topicID)
  }
  func unfileMemo(id: String, fromTopic topicID: String) async throws {
    try await current().unfileMemo(id: id, fromTopic: topicID)
  }

  func events() -> AsyncThrowingStream<ServerEvent, any Error> {
    do {
      return try current().events()
    } catch {
      return AsyncThrowingStream { $0.finish(throwing: error) }
    }
  }
}

/// The call routes follow the saved connection as every other call does; a client that has none is no connection.
nonisolated extension ReconfigurableAPIClient: CallAPI {
  private func callClient() throws -> any CallAPI {
    guard let client = try current() as? any CallAPI else { throw APIError.unauthorized }
    return client
  }

  func capabilities() async throws -> Capabilities { try await callClient().capabilities() }

  func startCall(_ request: StartCallRequest) async throws -> StartCallResponse {
    try await callClient().startCall(request)
  }

  func endCall(id: String) async throws -> VoiceCall { try await callClient().endCall(id: id) }
  func call(id: String) async throws -> CallDetail { try await callClient().call(id: id) }
}
