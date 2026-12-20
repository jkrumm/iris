import Foundation
import IrisCore

/// An `APIClient` that forwards to `base` and tells `ready` each time the event stream says `ready`: the stream connected,
/// at launch and after every drop. A list request that succeeds while the stream is down is not that, so only this signal
/// says the server is back with its stream (the open detail reloads on it). Every `memo.updated` / `memo.done` payload (id and
/// state) is handed to `states` in stream order, for the notifier's transitions. Every event is also handed to `mirror`, so the
/// main window's list can follow the one stream without a second connection.
nonisolated struct StreamTappingClient: APIClient {
  let base: any APIClient
  let ready: AsyncStream<Void>.Continuation
  var states: AsyncStream<MemoEvent>.Continuation?
  var mirror: AsyncStream<ServerEvent>.Continuation?

  func health() async throws -> Health { try await base.health() }
  func whoami() async throws -> Whoami { try await base.whoami() }
  func createMemo(_ request: CreateMemoRequest) async throws -> Memo { try await base.createMemo(request) }
  func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo { try await base.createTextMemo(request) }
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

  func events() -> AsyncThrowingStream<ServerEvent, any Error> {
    let upstream = base.events()
    let ready = ready
    let states = states
    let mirror = mirror
    return AsyncThrowingStream { continuation in
      let forwarding = Task {
        do {
          for try await event in upstream {
            switch event {
            case .ready: ready.yield()
            case .memoUpdated(let update), .memoDone(let update): states?.yield(update)
            case .memoDelta, .memoActivity, .askUpdated, .pinUpdated, .threadUpdated, .callUpdated: break
            }
            mirror?.yield(event)
            continuation.yield(event)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }
}
