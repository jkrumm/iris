import Foundation
import IrisCore
import Synchronization

/// Counts connection changes. A request that started under one count and finishes under another belongs to a server the Mac
/// is no longer connected to.
nonisolated final class ConnectionEpoch: Sendable {
  private let count = Mutex(0)

  var current: Int { count.withLock { $0 } }

  func advance() { count.withLock { $0 += 1 } }
}

/// The outbox's client: forwards to `base`, but a create that the old server answers after the connection moved to another
/// server fails as a transport error (a retry, which the new connection then sends) instead of returning a memo. The memo
/// would otherwise be recorded as created and inserted into the new server's History, where it does not exist.
/// Everything else is forwarded as it is.
nonisolated struct ConnectionBoundClient: APIClient {
  let base: any APIClient
  let epoch: ConnectionEpoch

  func createMemo(_ request: CreateMemoRequest) async throws -> Memo {
    let started = epoch.current
    return try stillCurrent(since: started, memo: try await base.createMemo(request))
  }

  func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo {
    let started = epoch.current
    return try stillCurrent(since: started, memo: try await base.createTextMemo(request))
  }

  private func stillCurrent(since started: Int, memo: Memo) throws -> Memo {
    guard epoch.current == started else { throw APIError.transport(.cancelled) }
    return memo
  }

  func health() async throws -> Health { try await base.health() }
  func whoami() async throws -> Whoami { try await base.whoami() }
  func uploadSegment(memoID: String, index: Int, data: Data) async throws {
    try await base.uploadSegment(memoID: memoID, index: index, data: data)
  }
  func uploadImage(data: Data, contentType: String) async throws -> UploadedImage {
    try await base.uploadImage(data: data, contentType: contentType)
  }
  func completeMemo(id: String, request: CompleteMemoRequest) async throws -> Memo {
    try await base.completeMemo(id: id, request: request)
  }
  func retryMemo(id: String, request: RetryMemoRequest) async throws -> Memo {
    try await base.retryMemo(id: id, request: request)
  }
  func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope) async throws -> Memo {
    try await base.setFlags(id: id, done: done, favorite: favorite, archived: archived, scope: scope)
  }
  func deleteMemo(id: String, scope: MemoScope) async throws -> Memo { try await base.deleteMemo(id: id, scope: scope) }
  func restoreMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await base.restoreMemo(id: id, scope: scope)
  }
  func listMemos(_ query: ListMemosQuery) async throws -> MemoPage { try await base.listMemos(query) }
  func memo(id: String) async throws -> MemoDetail { try await base.memo(id: id) }
  func listThreads(_ query: ListThreadsQuery) async throws -> ThreadPage { try await base.listThreads(query) }
  func thread(id: String) async throws -> ThreadDetail { try await base.thread(id: id) }
  func markThreadRead(id: String) async throws -> MemoThread { try await base.markThreadRead(id: id) }
  func result(id: String, query: MemoResultQuery) async throws -> MemoResult {
    try await base.result(id: id, query: query)
  }
  func registerDevice(_ request: RegisterDeviceRequest) async throws -> RegisterDeviceResponse {
    try await base.registerDevice(request)
  }
  func setPresence(_ request: PresenceRequest) async throws { try await base.setPresence(request) }
  func setActivityToken(memoID: String, request: ActivityTokenRequest) async throws {
    try await base.setActivityToken(memoID: memoID, request: request)
  }
  func stats(_ query: StatsQuery) async throws -> Stats { try await base.stats(query) }
  func asks(_ query: ListAsksQuery) async throws -> AskList { try await base.asks(query) }
  func ask(id: String) async throws -> Ask { try await base.ask(id: id) }
  func answerAsk(id: String, request: AnswerAskRequest) async throws -> Ask {
    try await base.answerAsk(id: id, request: request)
  }
  func pins() async throws -> PinList { try await base.pins() }
  func pin(key: String) async throws -> Pin { try await base.pin(key: key) }
  func presets() async throws -> PresetList { try await base.presets() }
  func topics() async throws -> TopicList { try await base.topics() }
  func createTopic(_ request: CreateTopicRequest) async throws -> Topic { try await base.createTopic(request) }
  func updateTopic(id: String, request: UpdateTopicRequest) async throws -> Topic {
    try await base.updateTopic(id: id, request: request)
  }
  func deleteTopic(id: String) async throws { try await base.deleteTopic(id: id) }
  func fileMemo(id: String, inTopic topicID: String) async throws {
    try await base.fileMemo(id: id, inTopic: topicID)
  }
  func unfileMemo(id: String, fromTopic topicID: String) async throws {
    try await base.unfileMemo(id: id, fromTopic: topicID)
  }
  func artifacts(_ query: ListArtifactsQuery) async throws -> ArtifactList { try await base.artifacts(query) }
  func events() -> AsyncThrowingStream<ServerEvent, any Error> { base.events() }
}
