import Foundation

/// The Iris server's HTTP API (`contracts/manifest.json`). Implementations throw `APIError` (or
/// `CancellationError`) and nothing else.
public protocol APIClient: Sendable {
  /// `GET /health`: the only unauthenticated route.
  func health() async throws -> Health
  /// `GET /v1/whoami`.
  func whoami() async throws -> Whoami
  /// `POST /v1/memos`: idempotent by `request.id`. With `request.threadId` the memo continues that thread (404 when unknown).
  func createMemo(_ request: CreateMemoRequest) async throws -> Memo
  /// `POST /v1/memos/text`: a memo typed instead of spoken. It is created `transcribed` with the text as its
  /// transcript and driven on; there is no upload and no `complete`. Idempotent by `request.id`:
  /// the same body returns the memo, another body for the id throws a 409 `APIError.server`.
  func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo
  /// `PUT /v1/memos/:id/segments/:n`: raw m4a bytes, idempotent by content.
  func uploadSegment(memoID: String, index: Int, data: Data) async throws
  /// `POST /v1/uploads`: one picture as raw PNG, JPEG or WebP bytes (at most 10 MB). The same bytes answer the same reference.
  /// A memo names the reference in `images`; an upload nothing refers to is deleted after 24 hours.
  func uploadImage(data: Data, contentType: String) async throws -> UploadedImage
  /// `POST /v1/memos/:id/complete`. Throws `APIError.missingSegments` while segments are absent.
  func completeMemo(id: String, request: CompleteMemoRequest) async throws -> Memo
  /// `POST /v1/memos/:id/retry`.
  func retryMemo(id: String, request: RetryMemoRequest) async throws -> Memo
  /// `PATCH /v1/memos/:id`: sets the flags that are not `nil` (at least one, else a 400 `APIError.server`). A soft-deleted
  /// memo is a 409.
  /// `scope: .thread` (`?scope=thread`) sets them on every live memo of the memo's thread, which is what a collapsed row means; the
  /// answer is the memo asked for.
  func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope) async throws -> Memo
  /// `DELETE /v1/memos/:id`: soft delete. The memo comes back with `deletedAt` and `purgeAt`; until then
  /// `restoreMemo(id:)` undoes it. Only a settled memo or a take still `receiving` (`MemoState.isDeletable`) can be deleted, else a 409; repeatable.
  /// After the delete of a `receiving` memo a late segment or `complete` is a 409 `bad_state`.
  /// `scope: .thread` deletes every live memo of the thread at one instant (all or none: a 409 while one is unsettled).
  func deleteMemo(id: String, scope: MemoScope) async throws -> Memo
  /// `POST /v1/memos/:id/restore`: the undo of `deleteMemo`. A 409 when the memo is not deleted, a 404 once it is purged.
  /// `scope: .thread` brings back every memo of the thread that was deleted together with this one.
  func restoreMemo(id: String, scope: MemoScope) async throws -> Memo
  /// `GET /v1/memos`: one page; pass the previous page's `nextCursor` to continue.
  func listMemos(_ query: ListMemosQuery) async throws -> MemoPage
  /// `GET /v1/memos/:id`.
  func memo(id: String) async throws -> MemoDetail
  /// `GET /v1/threads`: one page, newest update first; pass the previous page's `nextCursor` to continue.
  func listThreads(_ query: ListThreadsQuery) async throws -> ThreadPage
  /// `GET /v1/threads/:id`: the thread, its memos and the conversation built from them (no Hermes read).
  /// An unknown thread throws a 404 `APIError.server`.
  func thread(id: String) async throws -> ThreadDetail
  /// `POST /v1/threads/:id/read`: sets the read mark of the conversation's posts, which every device shares; the thread comes back
  /// with `unread` 0. An unknown thread throws a 404 `APIError.server`.
  func markThreadRead(id: String) async throws -> MemoThread
  /// `GET /v1/memos/:id/result`: long-polls up to `query.wait` seconds for a result-ready state.
  func result(id: String, query: MemoResultQuery) async throws -> MemoResult
  /// `POST /v1/devices/register`.
  func registerDevice(_ request: RegisterDeviceRequest) async throws -> RegisterDeviceResponse
  /// `PUT /v1/devices/presence`: a registered Mac says it is in use until a time, or no longer is. 400 for any other device.
  func setPresence(_ request: PresenceRequest) async throws
  /// `PUT /v1/memos/:id/activity-token`.
  func setActivityToken(memoID: String, request: ActivityTokenRequest) async throws
  /// `GET /v1/stats`: aggregates over the last `query.days` local days of the server (default 30).
  func stats(_ query: StatsQuery) async throws -> Stats
  /// `GET /v1/asks`: the asks (newest first), optionally of one state.
  func asks(_ query: ListAsksQuery) async throws -> AskList
  /// `GET /v1/asks/:id`.
  func ask(id: String) async throws -> Ask
  /// `POST /v1/asks/:id/answer`: the ask, answered. An ask that is no longer open throws `APIError.askClosed` carrying the ask
  /// as it stands (the answer that won); another device's answer is that case too.
  func answerAsk(id: String, request: AnswerAskRequest) async throws -> Ask
  /// `GET /v1/pins`: every pin, without its content.
  func pins() async throws -> PinList
  /// `GET /v1/presets`: the model presets a memo can ask for (`preset` on create and complete); empty when the server has none.
  func presets() async throws -> PresetList
  /// `GET /v1/pins/:key`: the pin with its content.
  func pin(key: String) async throws -> Pin
  /// `GET /v1/artifacts`: one page of the reply artifacts of the live memos, newest memo first.
  func artifacts(_ query: ListArtifactsQuery) async throws -> ArtifactList
  /// `GET /v1/topics`: every topic by its order, with the count and last activity of its conversations.
  func topics() async throws -> TopicList
  /// `POST /v1/topics`: 409 for a name another topic has (case-insensitive) and for a 41st topic.
  func createTopic(_ request: CreateTopicRequest) async throws -> Topic
  /// `PATCH /v1/topics/:id`: rename, change the emoji or the order; 409 for a taken name, 404 unknown.
  func updateTopic(id: String, request: UpdateTopicRequest) async throws -> Topic
  /// `DELETE /v1/topics/:id`: its conversations are freed, none is deleted.
  func deleteTopic(id: String) async throws
  /// `PUT /v1/topics/:id/items/:memoId`: files the memo's whole conversation in the topic (replacing another one and answering a
  /// suggestion); 404 for an unknown topic or memo.
  func fileMemo(id: String, inTopic topicID: String) async throws
  /// `DELETE /v1/topics/:id/items/:memoId`: takes the conversation out of the topic, or, when the topic is only the suggestion
  /// for it, turns the suggestion down for good.
  func unfileMemo(id: String, fromTopic topicID: String) async throws
  /// `GET /v1/events`: opens the SSE stream. It ends when the consumer stops iterating or the connection
  /// drops (the stream then throws); there is no replay, so a consumer refetches the list on reconnect.
  func events() -> AsyncThrowingStream<ServerEvent, any Error>
}

extension APIClient {
  /// `PATCH /v1/memos/:id` on the memo alone.
  public func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?) async throws -> Memo {
    try await setFlags(id: id, done: done, favorite: favorite, archived: archived, scope: .memo)
  }

  /// `DELETE /v1/memos/:id` on the memo alone.
  public func deleteMemo(id: String) async throws -> Memo {
    try await deleteMemo(id: id, scope: .memo)
  }

  /// `POST /v1/memos/:id/restore` on the memo alone.
  public func restoreMemo(id: String) async throws -> Memo {
    try await restoreMemo(id: id, scope: .memo)
  }
}
