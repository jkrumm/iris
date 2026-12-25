import Foundation

/// An `APIClient` that forwards to another one: a conformer names that client and writes only the calls it changes. A new
/// route gets its forward here and nowhere else. A conformer's method whose signature does not match the requirement is not
/// its witness, and the forward below answers the call instead.
public protocol ForwardingAPIClient: APIClient {
  /// The client the next call goes to, asked once per call. A throw fails that call, and ends an event stream with it.
  func forwardingTarget() throws -> any APIClient
}

extension ForwardingAPIClient {
  public func health() async throws -> Health { try await forwardingTarget().health() }
  public func whoami() async throws -> Whoami { try await forwardingTarget().whoami() }
  public func createMemo(_ request: CreateMemoRequest) async throws -> Memo {
    try await forwardingTarget().createMemo(request)
  }
  public func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo {
    try await forwardingTarget().createTextMemo(request)
  }
  public func uploadSegment(memoID: String, index: Int, data: Data) async throws {
    try await forwardingTarget().uploadSegment(memoID: memoID, index: index, data: data)
  }
  public func uploadImage(data: Data, contentType: String) async throws -> UploadedImage {
    try await forwardingTarget().uploadImage(data: data, contentType: contentType)
  }
  public func completeMemo(id: String, request: CompleteMemoRequest) async throws -> Memo {
    try await forwardingTarget().completeMemo(id: id, request: request)
  }
  public func retryMemo(id: String, request: RetryMemoRequest) async throws -> Memo {
    try await forwardingTarget().retryMemo(id: id, request: request)
  }
  public func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope) async throws -> Memo
  {
    try await forwardingTarget().setFlags(id: id, done: done, favorite: favorite, archived: archived, scope: scope)
  }
  public func deleteMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await forwardingTarget().deleteMemo(id: id, scope: scope)
  }
  public func restoreMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await forwardingTarget().restoreMemo(id: id, scope: scope)
  }
  public func listMemos(_ query: ListMemosQuery) async throws -> MemoPage {
    try await forwardingTarget().listMemos(query)
  }
  public func memo(id: String) async throws -> MemoDetail { try await forwardingTarget().memo(id: id) }
  public func listThreads(_ query: ListThreadsQuery) async throws -> ThreadPage {
    try await forwardingTarget().listThreads(query)
  }
  public func thread(id: String) async throws -> ThreadDetail { try await forwardingTarget().thread(id: id) }
  public func markThreadRead(id: String) async throws -> MemoThread {
    try await forwardingTarget().markThreadRead(id: id)
  }
  public func result(id: String, query: MemoResultQuery) async throws -> MemoResult {
    try await forwardingTarget().result(id: id, query: query)
  }
  public func registerDevice(_ request: RegisterDeviceRequest) async throws -> RegisterDeviceResponse {
    try await forwardingTarget().registerDevice(request)
  }
  public func setPresence(_ request: PresenceRequest) async throws { try await forwardingTarget().setPresence(request) }
  public func setActivityToken(memoID: String, request: ActivityTokenRequest) async throws {
    try await forwardingTarget().setActivityToken(memoID: memoID, request: request)
  }
  public func stats(_ query: StatsQuery) async throws -> Stats { try await forwardingTarget().stats(query) }
  public func asks(_ query: ListAsksQuery) async throws -> AskList { try await forwardingTarget().asks(query) }
  public func ask(id: String) async throws -> Ask { try await forwardingTarget().ask(id: id) }
  public func answerAsk(id: String, request: AnswerAskRequest) async throws -> Ask {
    try await forwardingTarget().answerAsk(id: id, request: request)
  }
  public func pins() async throws -> PinList { try await forwardingTarget().pins() }
  public func artifacts(_ query: ListArtifactsQuery) async throws -> ArtifactList {
    try await forwardingTarget().artifacts(query)
  }
  public func pin(key: String) async throws -> Pin { try await forwardingTarget().pin(key: key) }
  public func presets() async throws -> PresetList { try await forwardingTarget().presets() }
  public func topics() async throws -> TopicList { try await forwardingTarget().topics() }
  public func createTopic(_ request: CreateTopicRequest) async throws -> Topic {
    try await forwardingTarget().createTopic(request)
  }
  public func updateTopic(id: String, request: UpdateTopicRequest) async throws -> Topic {
    try await forwardingTarget().updateTopic(id: id, request: request)
  }
  public func deleteTopic(id: String) async throws { try await forwardingTarget().deleteTopic(id: id) }
  public func fileMemo(id: String, inTopic topicID: String) async throws {
    try await forwardingTarget().fileMemo(id: id, inTopic: topicID)
  }
  public func unfileMemo(id: String, fromTopic topicID: String) async throws {
    try await forwardingTarget().unfileMemo(id: id, fromTopic: topicID)
  }

  public func events() -> AsyncThrowingStream<ServerEvent, any Error> {
    do {
      return try forwardingTarget().events()
    } catch {
      return AsyncThrowingStream { $0.finish(throwing: error) }
    }
  }
}
