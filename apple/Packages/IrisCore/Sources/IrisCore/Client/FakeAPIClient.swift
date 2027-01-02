import CryptoKit
import Foundation

/// An in-memory `APIClient` for tests and previews in any package. It behaves like a small server:
/// memos are stored, segments are tracked, `complete` reports missing segments, `result` answers from
/// the stored state. It records every call and lets a test script failures and results.
public actor FakeAPIClient: APIClient {
  /// How long a deleted memo stays restorable (the server's purge window, 10 minutes).
  public static let purgeWindow: TimeInterval = 600

  /// A call as the client saw it. Segment bytes are reduced to their count.
  public enum Call: Hashable, Sendable {
    case health
    case whoami
    case createMemo(CreateMemoRequest)
    case createTextMemo(CreateTextMemoRequest)
    case uploadSegment(memoID: String, index: Int, byteCount: Int)
    case uploadImage(byteCount: Int, contentType: String)
    case completeMemo(id: String, request: CompleteMemoRequest)
    case retryMemo(id: String, request: RetryMemoRequest)
    case stopMemo(id: String)
    case setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope = .memo)
    case deleteMemo(id: String, scope: MemoScope = .memo)
    case restoreMemo(id: String, scope: MemoScope = .memo)
    case listMemos(ListMemosQuery)
    case memo(id: String)
    case listThreads(ListThreadsQuery)
    case thread(id: String)
    case markThreadRead(id: String)
    case result(id: String, query: MemoResultQuery)
    case registerDevice(RegisterDeviceRequest)
    case setActivityToken(memoID: String, request: ActivityTokenRequest)
    case setPresence(PresenceRequest)
    case stats(StatsQuery)
    case asks(ListAsksQuery)
    case ask(id: String)
    case answerAsk(id: String, request: AnswerAskRequest)
    case pins
    case pin(key: String)
    case presets
    case replacePresets(ReplacePresetsRequest)
    case resetPresets
    case artifacts(ListArtifactsQuery)
    case startCall(StartCallRequest)
    case endCall(id: String)
    case callDetail(id: String)
  }

  /// The endpoints a failure can be scripted for.
  public enum Endpoint: Hashable, Sendable {
    case health, whoami, createMemo, createTextMemo, uploadSegment, uploadImage, completeMemo, retryMemo, stopMemo
    case setFlags, deleteMemo, restoreMemo
    case listMemos, memo, listThreads, thread, markThreadRead, result
    case registerDevice, setActivityToken, setPresence, stats
    case listAsks, ask, answerAsk, listPins, pin, artifacts, presets
    case startCall, endCall, callDetail, capabilities
  }

  /// A response a test holds back. The call runs against the fake's state at once; only its answer waits.
  /// Create one with ``FakeAPIClient/hold(_:)``, wait for the call with ``waitUntilHeld()``, then ``release()``.
  public struct Gate: Sendable {
    private let held: AsyncStream<Void>
    private let heldSignal: AsyncStream<Void>.Continuation
    private let open: AsyncStream<Void>
    private let openSignal: AsyncStream<Void>.Continuation

    init() {
      (held, heldSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      (open, openSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Returns once the held call has run and is waiting for ``release()``.
    public func waitUntilHeld() async {
      for await _ in held { return }
    }

    /// Lets the held call answer (with its result or its error). Releasing before the call arrives is fine.
    public func release() {
      openSignal.yield()
      openSignal.finish()
    }

    fileprivate func hold() async {
      heldSignal.yield()
      for await _ in open { return }
    }
  }

  public private(set) var calls: [Call] = []
  public private(set) var memos: [String: MemoDetail] = [:]
  public private(set) var threads: [String: ThreadDetail] = [:]
  public private(set) var segments: [String: [Int: Data]] = [:]
  /// The pictures `uploadImage` stored, by reference.
  public private(set) var uploads: [String: Data] = [:]
  public private(set) var activityTokens: [String: String] = [:]
  public private(set) var askRecords: [String: Ask] = [:]
  public private(set) var pinRecords: [String: Pin] = [:]
  public var deviceID: String
  public var healthResponse = Health(status: .ok, degraded: [], inflight: 0)
  public var statsResponse = Stats(days: 30, from: "1970-01-01", to: "1970-01-30")
  /// What `presets()` answers; empty is a server without presets.
  public private(set) var presetItems: [ModelPreset] = []
  /// The list `resetPresets()` returns to.
  private var configuredPresets: [ModelPreset] = []
  /// What can be chosen for a list; `nil` answers as a server that cannot read its models.
  private var presetModels: [PresetModel]? = [
    PresetModel(id: "claude-haiku-5-5", name: "Haiku 5.5"),
    PresetModel(id: "claude-sonnet-5-6", name: "Sonnet 5.6"),
    PresetModel(id: "claude-opus-5-6", name: "Opus 5.6"),
  ]
  /// The calls the fake started, by id; at most one is live, as on the server.
  public private(set) var callRecords: [String: VoiceCall] = [:]
  /// What the owner and the voice said in each call, as a test or a preview scripts it with ``setCallMessages(_:for:)``.
  private var callSpeech: [String: [CallMessage]] = [:]
  /// What the next call says and does, for a UI test or a preview: the owner's sentence, the voice's answer and the line of what
  /// Hermes does, all stored and sent `delay` after the call starts, as the server's progress is.
  public var callScript: CallScript?
  /// What `call(id:)` answers as the cost of an ended call; nil answers none, as an older server does.
  private var callCost: CallCost?
  /// What `capabilities()` answers; the fake server offers calls unless a test says otherwise.
  public private(set) var capabilitiesAnswer = Capabilities(calls: true)

  private let now: @Sendable () -> Date
  private var failures: [Endpoint: [APIError]] = [:]
  private var gates: [Endpoint: [Gate]] = [:]
  private var scriptedResults: [String: [MemoResult]] = [:]
  private let eventStream: AsyncThrowingStream<ServerEvent, any Error>
  private let eventContinuation: AsyncThrowingStream<ServerEvent, any Error>.Continuation

  public init(deviceID: String = "fake-device", now: @escaping @Sendable () -> Date = { Date() }) {
    self.deviceID = deviceID
    self.now = now
    (eventStream, eventContinuation) = AsyncThrowingStream<ServerEvent, any Error>.makeStream()
  }

  // MARK: Scripting

  /// Makes the next call to `endpoint` throw `error`. Queued errors are consumed one per call, in order.
  /// Every list request fails until this is set back: a server that is not reached.
  public func setListDown(_ down: Bool) {
    listIsDown = down
  }

  private var listIsDown = false

  /// Makes the next upload of segment `index` throw `error`.
  public func failSegment(_ index: Int, with error: APIError) {
    segmentFailures[index] = error
  }

  private var segmentFailures: [Int: APIError] = [:]

  /// Every thread request fails until this is set back.
  public func setThreadDown(_ down: Bool) {
    threadIsDown = down
  }

  private var threadIsDown = false

  public func enqueueFailure(_ error: APIError, for endpoint: Endpoint) {
    failures[endpoint, default: []].append(error)
  }

  /// Holds back the answer of the next call to `endpoint` (its result or its scripted failure) until the returned
  /// gate is released; the call's effect on the fake's state happens at once, as on a server whose response is slow.
  /// Queued gates are consumed one per call, in order. Gated endpoints: `health`, `listMemos`, `memo`, `setFlags`,
  /// `deleteMemo`, `restoreMemo`, `createTextMemo`, `completeMemo`, `setActivityToken` and `stats`.
  public func hold(_ endpoint: Endpoint) -> Gate {
    let gate = Gate()
    gates[endpoint, default: []].append(gate)
    return gate
  }

  /// Queues the answers `result(id:)` gives before it falls back to the stored memo's state.
  public func enqueueResults(_ results: [MemoResult], for memoID: String) {
    scriptedResults[memoID, default: []].append(contentsOf: results)
  }

  /// Sets the presets `presets()` answers; an empty list is a server without presets.
  public func setPresets(_ items: [ModelPreset]) {
    presetItems = items
    configuredPresets = items
  }

  /// Sets the models a list can be given; `nil` is a server that cannot read them.
  public func setPresetModels(_ models: [PresetModel]?) {
    presetModels = models
  }

  /// Stores a memo as if the server already had it.
  public func seed(_ detail: MemoDetail) {
    memos[detail.id] = detail
  }

  /// Stores a thread as if the server already had it; a memo may then continue it.
  public func seed(_ thread: ThreadDetail) {
    threads[thread.id] = thread
  }

  /// Moves a stored memo through the pipeline the way a running server would, without a runner: the memo takes `state`
  /// and, when given, the transcript, reply and summary; its thread (when it has one) follows with the user and assistant
  /// messages; `memo.updated` (and `memo.done` once result-ready) is emitted. An unknown id is a 404.
  public func advance(
    _ id: String, to state: MemoState, transcript: String? = nil, replyText: String? = nil, summary: MemoSummary? = nil
  ) throws {
    guard var detail = memos[id] else { throw notFound("memo not found") }
    let timestamp = now()
    detail.memo.state = state
    if let transcript { detail.memo.transcript = transcript }
    if let replyText { detail.memo.replyText = replyText }
    if let summary { detail.memo.summary = summary }
    detail.memo.updatedAt = timestamp
    store(detail)
    follow(detail.memo, transcript: transcript, replyText: replyText)
    let event = MemoEvent(id: id, state: state, at: timestamp)
    eventContinuation.yield(.memoUpdated(event))
    if state.isResultReady { eventContinuation.yield(.memoDone(event)) }
  }

  /// What the server does as a memo's turn starts: a memo without a thread opens its own, so a follow-up can continue it while the
  /// reply streams, and `memo.updated` is emitted. An unknown id is a 404.
  public func openThread(_ id: String) throws {
    guard var detail = memos[id] else { throw notFound("memo not found") }
    guard detail.memo.threadId == nil else { return }
    detail.memo.threadId = id
    store(detail)
    eventContinuation.yield(.memoUpdated(MemoEvent(id: id, state: detail.memo.state, at: now())))
  }

  /// Stores an ask as if the server already had it.
  public func seed(_ ask: Ask) {
    askRecords[ask.id] = ask
  }

  /// Stores a pin as if the server already had it.
  public func seed(_ pin: Pin) {
    pinRecords[pin.key] = pin
  }

  /// Moves a stored ask to `state` the way the server does (a lapse takes the fallback, a withdraw closes it) and emits
  /// `ask.updated`. An unknown id is a 404.
  public func close(askID id: String, as state: AskState, outcome: AskOutcome? = nil, answer: AskAnswer? = nil) throws {
    guard var ask = askRecords[id] else { throw notFound("ask not found") }
    ask.state = state
    ask.closedAt = now()
    if let answer { ask.answer = answer }
    if let outcome { ask.outcome = outcome }
    askRecords[id] = ask
    eventContinuation.yield(.askUpdated(AskEvent(id: id, state: state)))
  }

  /// The sender reports what it did with the answer; emits `ask.updated`. An unknown id is a 404.
  public func report(outcome: AskOutcome, forAskID id: String) throws {
    guard var ask = askRecords[id] else { throw notFound("ask not found") }
    ask.outcome = outcome
    askRecords[id] = ask
    eventContinuation.yield(.askUpdated(AskEvent(id: id, state: ask.state)))
  }

  /// Mirrors a memo's new state into its thread: the memo itself, then its messages.
  private func follow(_ memo: Memo, transcript: String?, replyText: String?) {
    guard let threadId = memo.threadId, var thread = threads[threadId] else { return }
    if let index = thread.memos.firstIndex(where: { $0.id == memo.id }) { thread.memos[index] = memo }
    if let transcript, !thread.messages.contains(where: { $0.memoId == memo.id && $0.role == .user }) {
      thread.messages.append(
        ThreadMessage(memoId: memo.id, role: .user, content: transcript, createdAt: memo.createdAt))
    }
    if let replyText, !thread.messages.contains(where: { $0.memoId == memo.id && $0.role == .assistant }) {
      thread.messages.append(
        ThreadMessage(memoId: memo.id, role: .assistant, content: replyText, createdAt: memo.updatedAt))
    }
    thread.thread.updatedAt = memo.updatedAt
    thread.thread.lastMemoId = memo.id
    threads[threadId] = thread
  }

  public func setHealth(_ health: Health) { healthResponse = health }

  public func setStats(_ stats: Stats) { statsResponse = stats }

  /// Pushes an event to the consumer of `events()`. The stream has a single consumer.
  public nonisolated func emit(_ event: ServerEvent) {
    eventContinuation.yield(event)
  }

  /// Ends the `events()` stream, with an error when given.
  public nonisolated func finishEvents(throwing error: (any Error)? = nil) {
    eventContinuation.finish(throwing: error)
  }

  // MARK: APIClient

  public func health() async throws -> Health {
    calls.append(.health)
    return try await respond(.health) { healthResponse }
  }

  public func whoami() async throws -> Whoami {
    calls.append(.whoami)
    try failIfScripted(.whoami)
    return Whoami(device: deviceID)
  }

  public func createMemo(_ request: CreateMemoRequest) async throws -> Memo {
    calls.append(.createMemo(request))
    try failIfScripted(.createMemo)
    if let existing = memos[request.id]?.memo {
      try requireSameThread(existing, request.threadId)
      return existing
    }
    try requireThread(request.threadId, mode: request.mode)
    let timestamp = now()
    let memo = Memo(
      id: request.id, mode: request.mode, device: deviceID, startedAt: request.startedAt, state: .receiving,
      threadId: request.threadId, preset: request.preset, createdAt: timestamp, updatedAt: timestamp)
    memos[request.id] = MemoDetail(memo: memo, steps: [])
    attach(memo)
    return memo
  }

  /// Mirrors the server's rules without a runner: the memo is created `transcribed` and stays there.
  public func createTextMemo(_ request: CreateTextMemoRequest) async throws -> Memo {
    calls.append(.createTextMemo(request))
    return try await respond(.createTextMemo) { try storeTextMemo(request) }
  }

  private func storeTextMemo(_ request: CreateTextMemoRequest) throws -> Memo {
    let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasImages = !(request.images ?? []).isEmpty
    guard !text.isEmpty || hasImages, text.unicodeScalars.count <= CreateTextMemoRequest.maxTextCharacters else {
      throw APIError.server(
        status: 400, body: ErrorBody(error: .badRequest, message: "text must be 1-20000 characters"))
    }
    if let existing = memos[request.id]?.memo {
      guard existing.mode == request.mode, existing.startedAt == request.startedAt,
        existing.transcript == (text.isEmpty ? Self.picturesOnlyText : text),
        existing.isTyped, existing.threadId == request.threadId
      else {
        throw APIError.server(
          status: 409, body: ErrorBody(error: .conflict, message: "memo already exists with another body"))
      }
      return existing
    }
    try requireThread(request.threadId, mode: request.mode)
    let images = try storedImages(request.images, mode: request.mode)
    let timestamp = now()
    let memo = Memo(
      id: request.id, mode: request.mode, device: deviceID, startedAt: request.startedAt, state: .transcribed,
      transcript: text.isEmpty ? Self.picturesOnlyText : text, threadId: request.threadId, preset: request.preset,
      images: images, isTyped: true, createdAt: timestamp, updatedAt: timestamp)
    memos[request.id] = MemoDetail(memo: memo, steps: [])
    attach(memo)
    return memo
  }

  public func uploadSegment(memoID: String, index: Int, data: Data) async throws {
    calls.append(.uploadSegment(memoID: memoID, index: index, byteCount: data.count))
    try failIfScripted(.uploadSegment)
    if let error = segmentFailures.removeValue(forKey: index) { throw error }
    guard let detail = memos[memoID] else { throw notFound("memo not found") }
    guard !detail.memo.isDeleted else { throw badState("memo \(memoID) is deleted") }
    segments[memoID, default: [:]][index] = data
  }

  /// Stores a picture like the server: the same bytes answer the same reference. The fake cannot decode it, so every picture is
  /// 1600 by 1067.
  public func uploadImage(data: Data, contentType: String) async throws -> UploadedImage {
    calls.append(.uploadImage(byteCount: data.count, contentType: contentType))
    try failIfScripted(.uploadImage)
    let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    let ref = "iris-image:" + digest
    uploads[ref] = data
    return UploadedImage(ref: ref, width: 1600, height: 1067)
  }

  public func completeMemo(id: String, request: CompleteMemoRequest) async throws -> Memo {
    calls.append(.completeMemo(id: id, request: request))
    return try await respond(.completeMemo) {
      guard var detail = memos[id] else { throw notFound("memo not found") }
      guard !detail.memo.isDeleted else { throw badState("memo \(id) is deleted") }
      let received = Set(segments[id, default: [:]].keys)
      let missing = (0..<request.segmentCount).filter { !received.contains($0) }
      guard missing.isEmpty else {
        throw APIError.missingSegments(
          message: "segments missing: \(missing.map(String.init).joined(separator: ", "))", missing: missing)
      }
      if detail.memo.state == .receiving {
        detail.memo.images = try storedImages(request.images, mode: detail.memo.mode)
      }
      detail.memo.state = .received
      detail.memo.segmentCount = request.segmentCount
      if let preset = request.preset { detail.memo.preset = preset }
      detail.memo.updatedAt = now()
      memos[id] = detail
      return detail.memo
    }
  }

  /// Ends a running memo at once as the server would later: `notified` and `stopped`, with the reply it has.
  public func stopMemo(id: String) async throws -> Memo {
    calls.append(.stopMemo(id: id))
    try failIfScripted(.stopMemo)
    guard var detail = memos[id] else { throw notFound("memo not found") }
    guard !detail.memo.state.isResultReady else {
      throw APIError.server(status: 409, body: ErrorBody(error: .notRunning, message: "no turn is running"))
    }
    detail.memo.state = .notified
    detail.memo.stopped = true
    detail.memo.updatedAt = now()
    detail.partialReply = nil
    memos[id] = detail
    follow(detail.memo, transcript: nil, replyText: nil)
    return detail.memo
  }

  public func retryMemo(id: String, request: RetryMemoRequest) async throws -> Memo {
    calls.append(.retryMemo(id: id, request: request))
    try failIfScripted(.retryMemo)
    guard var detail = memos[id] else { throw notFound("memo not found") }
    // The server also takes `summarize` on a `notified` memo whose summarize step failed (it was skipped, the memo ended
    // without a summary): back to `acted`, the failed row cleared, nothing driving it on.
    if detail.memo.state == .notified, request.from == .summarize,
      detail.steps.contains(where: { $0.step == .summarize && $0.status == .failed })
    {
      detail.steps.removeAll { $0.step == .summarize || $0.step == .notify }
      detail.memo.state = .acted
      detail.memo.updatedAt = now()
      memos[id] = detail
      return detail.memo
    }
    guard detail.memo.state == .failed else {
      throw APIError.server(status: 409, body: ErrorBody(error: .badState, message: "retry needs a failed memo"))
    }
    detail.memo.state = .received
    detail.memo.failedStep = nil
    detail.memo.error = nil
    detail.memo.updatedAt = now()
    memos[id] = detail
    return detail.memo
  }

  /// Soft-deletes (`DELETE`), flags (`PATCH`) and restores like the server; a deleted memo past `purgeWindow` is gone
  /// the next time anything looks, which is the server's purge.
  public func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope) async throws -> Memo
  {
    calls.append(.setFlags(id: id, done: done, favorite: favorite, archived: archived, scope: scope))
    return try await respond(.setFlags) {
      purgeExpired()
      guard let asked = memos[id] else { throw notFound("memo not found") }
      guard done != nil || favorite != nil || archived != nil else {
        throw APIError.server(
          status: 400, body: ErrorBody(error: .badRequest, message: "set at least one of done, favorite, archived"))
      }
      guard !asked.memo.isDeleted else { throw badState("memo \(id) is deleted") }
      for targetID in liveIDs(of: asked.memo, scope: scope) {
        guard var detail = memos[targetID] else { continue }
        if let done { detail.memo.done = done }
        if let favorite { detail.memo.favorite = favorite }
        if let archived { detail.memo.archived = archived }
        detail.memo.updatedAt = now()
        store(detail)
      }
      return memos[id]?.memo ?? asked.memo
    }
  }

  public func deleteMemo(id: String, scope: MemoScope) async throws -> Memo {
    calls.append(.deleteMemo(id: id, scope: scope))
    return try await respond(.deleteMemo) {
      purgeExpired()
      guard let asked = memos[id] else { throw notFound("memo not found") }
      if asked.memo.isDeleted { return asked.memo }
      let targets = liveIDs(of: asked.memo, scope: scope).compactMap { memos[$0] }
      // All or none: one unsettled turn refuses the whole delete.
      if let busy = targets.first(where: { !$0.memo.state.isDeletable }) {
        throw badState(
          "memo \(busy.id) is \(busy.memo.state.rawValue), only settled or receiving memos can be deleted")
      }
      let timestamp = now()
      for var detail in targets {
        detail.memo.deletedAt = timestamp
        detail.memo.purgeAt = timestamp.addingTimeInterval(Self.purgeWindow)
        detail.memo.updatedAt = timestamp
        store(detail)
      }
      return memos[id]?.memo ?? asked.memo
    }
  }

  public func restoreMemo(id: String, scope: MemoScope) async throws -> Memo {
    calls.append(.restoreMemo(id: id, scope: scope))
    return try await respond(.restoreMemo) {
      purgeExpired()
      guard let asked = memos[id] else { throw notFound("memo not found") }
      guard asked.memo.isDeleted else { throw badState("memo \(id) is not deleted") }
      // One delete of a conversation took every turn at one instant; its undo brings them all back.
      let together = memos.values.filter { other in
        other.id == id
          || (scope == .thread && asked.memo.threadId != nil && other.memo.threadId == asked.memo.threadId
            && other.memo.deletedAt == asked.memo.deletedAt)
      }
      for var detail in together where detail.memo.isDeleted {
        detail.memo.deletedAt = nil
        detail.memo.purgeAt = nil
        detail.memo.updatedAt = now()
        store(detail)
      }
      return memos[id]?.memo ?? asked.memo
    }
  }

  /// The live memos a change of `scope` reaches: the memo, or every live memo of its thread.
  private func liveIDs(of memo: Memo, scope: MemoScope) -> [String] {
    guard scope == .thread, let threadId = memo.threadId else { return [memo.id] }
    return memos.values.map(\.memo).filter { $0.threadId == threadId && !$0.isDeleted }.map(\.id)
  }

  /// Mirrors the server's list rules: deleted memos never show, archived ones only with `archived`, `kind` matches the
  /// memo's kind (exact, case- and whitespace-insensitive) and `thread` keeps the memos of a conversation (a thread with two or more live memos).
  public func listMemos(_ query: ListMemosQuery) async throws -> MemoPage {
    calls.append(.listMemos(query))
    return try await respond(.listMemos) {
      if listIsDown { throw APIError.transport(.notConnectedToInternet) }
      return page(for: query)
    }
  }

  private func page(for query: ListMemosQuery) -> MemoPage {
    purgeExpired()
    let live = memos.values.map(\.memo).filter { !$0.isDeleted }
    // A conversation is a thread with at least two live memos (a memo alone in its own session is none), like the server.
    let byThread = Dictionary(grouping: live.filter { $0.threadId != nil }, by: { $0.threadId ?? "" })
      .mapValues { $0.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) } }
    let matching =
      live
      .filter { memo in
        let turns = memo.threadId.flatMap { byThread[$0] } ?? [memo]
        // Collapsed, a conversation is its newest memo; a favorite or a hit in any turn counts for it.
        if query.collapse, let newest = turns.last, newest.id != memo.id { return false }
        let favorite = query.collapse ? turns.contains(where: \.favorite) : memo.favorite
        let found =
          query.collapse ? turns.contains { Self.matches($0, search: query.q) } : Self.matches(memo, search: query.q)
        return memo.archived == query.archived && (!query.favorite || favorite)
          && (query.state.map { memo.state == $0 } ?? true)
          && (query.kind.map { Self.normalized($0) == memo.kind.map(Self.normalized) } ?? true)
          && (!query.thread || turns.count >= 2) && found
          && (query.transcripts.map { ($0 == .only) == (memo.mode == .transcribe) } ?? true)
      }
      .map { memo -> Memo in
        // A thread holding posts is a conversation from its first memo on, with the posts after the read mark.
        let unread = memo.threadId.flatMap { threads[$0]?.thread.unread } ?? 0
        guard query.collapse, let threadId = memo.threadId, let turns = byThread[threadId],
          turns.count >= 2 || unread > 0, let first = turns.first
        else { return memo }
        var row = memo
        row.favorite = turns.contains(where: \.favorite)
        row.conversation = MemoConversation(
          id: first.id,
          title: unread > 0
            ? (threads[threadId]?.thread.title ?? "") : first.summary?.headline ?? first.transcript ?? "",
          turns: turns.count, unread: unread > 0 ? unread : nil)
        return row
      }
      .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    let start = query.cursor.flatMap(Int.init) ?? 0
    let limit = query.limit ?? 50
    guard start < matching.count else { return MemoPage(items: []) }
    let end = min(start + limit, matching.count)
    return MemoPage(items: Array(matching[start..<end]), nextCursor: end < matching.count ? String(end) : nil)
  }

  private static func normalized(_ kind: String) -> String {
    kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  /// Every term of `search` is a case- and diacritic-insensitive prefix of a word of the transcript or headline.
  private static func matches(_ memo: Memo, search: String?) -> Bool {
    let terms = (search ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    if terms.isEmpty { return true }
    let words = [memo.transcript, memo.summary?.headline].compactMap { $0 }
      .flatMap { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) }
      .map { String($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    return terms.allSatisfy { term in
      let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      return words.contains { $0.hasPrefix(folded) }
    }
  }

  public func memo(id: String) async throws -> MemoDetail {
    calls.append(.memo(id: id))
    return try await respond(.memo) {
      purgeExpired()
      guard let detail = memos[id] else { throw notFound("memo not found") }
      return detail
    }
  }

  public func listThreads(_ query: ListThreadsQuery) async throws -> ThreadPage {
    calls.append(.listThreads(query))
    try failIfScripted(.listThreads)
    let newestFirst = threads.values.map(\.thread)
      .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
    let start = query.cursor.flatMap(Int.init) ?? 0
    let limit = query.limit ?? 20
    guard start < newestFirst.count else { return ThreadPage(items: []) }
    let end = min(start + limit, newestFirst.count)
    return ThreadPage(items: Array(newestFirst[start..<end]), nextCursor: end < newestFirst.count ? String(end) : nil)
  }

  public func thread(id: String) async throws -> ThreadDetail {
    calls.append(.thread(id: id))
    return try await respond(.thread) {
      if threadIsDown { throw APIError.transport(.notConnectedToInternet) }
      guard let detail = threads[id] ?? storedThread(id: id) else { throw notFound("thread not found") }
      return detail
    }
  }

  public func markThreadRead(id: String) async throws -> MemoThread {
    calls.append(.markThreadRead(id: id))
    return try await respond(.markThreadRead) {
      guard var detail = threads[id] else {
        guard let derived = storedThread(id: id) else { throw notFound("thread not found") }
        return derived.thread
      }
      detail.thread.unread = 0
      threads[id] = detail
      emit(.threadUpdated(ThreadEvent(id: id, unread: 0)))
      return detail.thread
    }
  }

  /// Another device set the read mark of `id`: the unread count goes to zero and `thread.updated` is emitted, with no call recorded.
  public func readElsewhere(thread id: String) {
    guard var detail = threads[id] else { return }
    detail.thread.unread = 0
    threads[id] = detail
    emit(.threadUpdated(ThreadEvent(id: id, unread: 0)))
  }

  /// A thread nobody seeded but stored memos name as theirs (every Hermes memo has its own session after `act`): built from
  /// those memos, oldest first, the user message from the transcript and the assistant message from the reply. It is derived
  /// on every read, so a continuation created through the fake is in it at once.
  private func storedThread(id: String) -> ThreadDetail? {
    let members = memos.values.map(\.memo)
      .filter { $0.threadId == id && !$0.isDeleted }
      .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    guard let first = members.first, let last = members.last else { return nil }
    var messages: [ThreadMessage] = []
    for memo in members {
      if let transcript = memo.transcript {
        messages.append(ThreadMessage(memoId: memo.id, role: .user, content: transcript, createdAt: memo.createdAt))
      }
      if let replyText = memo.replyText {
        messages.append(ThreadMessage(memoId: memo.id, role: .assistant, content: replyText, createdAt: memo.updatedAt))
      }
    }
    let thread = MemoThread(
      id: id, kind: first.mode == .transcribe ? "transcript" : "hermes",
      title: first.summary?.headline ?? first.transcript ?? "", createdAt: first.createdAt,
      updatedAt: last.updatedAt, lastMemoId: last.id)
    return ThreadDetail(thread: thread, memos: members, messages: messages)
  }

  public func result(id: String, query: MemoResultQuery) async throws -> MemoResult {
    calls.append(.result(id: id, query: query))
    try failIfScripted(.result)
    if var queue = scriptedResults[id], !queue.isEmpty {
      let next = queue.removeFirst()
      scriptedResults[id] = queue
      return next
    }
    guard let detail = memos[id] else { throw notFound("memo not found") }
    return detail.memo.state.isResultReady ? .ready(detail.memo) : .pending(detail.memo)
  }

  public func registerDevice(_ request: RegisterDeviceRequest) async throws -> RegisterDeviceResponse {
    calls.append(.registerDevice(request))
    try failIfScripted(.registerDevice)
    var apnsEnv: APNsEnvironment?
    if case .set(let value) = request.apnsEnv { apnsEnv = value }
    return RegisterDeviceResponse(
      device: deviceID, name: request.name, platform: request.platform, apnsEnv: apnsEnv,
      hasApnsToken: Self.isSet(request.apnsToken), hasPushToStartToken: Self.isSet(request.pushToStartToken),
      registeredAt: now())
  }

  public func setPresence(_ request: PresenceRequest) async throws {
    calls.append(.setPresence(request))
    try await respond(.setPresence) {}
  }

  public func setActivityToken(memoID: String, request: ActivityTokenRequest) async throws {
    calls.append(.setActivityToken(memoID: memoID, request: request))
    try await respond(.setActivityToken) {
      guard memos[memoID] != nil else { throw notFound("memo not found") }
      activityTokens[memoID] = request.token
    }
  }

  public func stats(_ query: StatsQuery) async throws -> Stats {
    calls.append(.stats(query))
    return try await respond(.stats) { statsResponse }
  }

  public func asks(_ query: ListAsksQuery) async throws -> AskList {
    calls.append(.asks(query))
    return try await respond(.listAsks) {
      AskList(
        items: askRecords.values.filter { query.state == nil || $0.state == query.state }
          .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) })
    }
  }

  public func ask(id: String) async throws -> Ask {
    calls.append(.ask(id: id))
    return try await respond(.ask) {
      guard let ask = askRecords[id] else { throw notFound("ask not found") }
      return ask
    }
  }

  /// Answers like the server: the option must be one of the ask's, the text must fit its mode, and an ask that is no longer open
  /// is a 409 `askClosed` carrying the ask as it stands.
  public func answerAsk(id: String, request: AnswerAskRequest) async throws -> Ask {
    calls.append(.answerAsk(id: id, request: request))
    return try await respond(.answerAsk) {
      guard var ask = askRecords[id] else { throw notFound("ask not found") }
      guard ask.state == .open else {
        // As the server: an identical repeat of the standing answer is a 200, another answer a 409 `conflict`, a lapsed or
        // withdrawn ask a 409 `bad_state`; the two 409s carry the ask.
        if ask.state == .answered, let answer = ask.answer {
          if answer.option == request.option && answer.text == request.text { return ask }
          throw APIError.askClosed(message: "ask \(id) is already answered", ask: ask)
        }
        throw APIError.askClosed(message: "ask \(id) is \(ask.state.rawValue)", ask: ask)
      }
      if let option = request.option, ask.option(id: option) == nil {
        throw APIError.server(status: 400, body: ErrorBody(error: .badRequest, message: "unknown option \(option)"))
      }
      let hasText = request.text?.isEmpty == false
      let invalid =
        (request.option == nil && !hasText) || (hasText && ask.text == .off) || (ask.text == .required && !hasText)
      if invalid {
        throw APIError.server(
          status: 400, body: ErrorBody(error: .badRequest, message: "the answer does not fit the ask"))
      }
      let timestamp = now()
      ask.state = .answered
      ask.closedAt = timestamp
      ask.answer = AskAnswer(option: request.option, text: request.text, device: deviceID, at: timestamp)
      askRecords[id] = ask
      eventContinuation.yield(.askUpdated(AskEvent(id: id, state: .answered)))
      return ask
    }
  }

  public func pins() async throws -> PinList {
    calls.append(.pins)
    return try await respond(.listPins) {
      PinList(
        items: pinRecords.values.sorted { ($0.updatedAt, $0.key) > ($1.updatedAt, $1.key) }.map { pin in
          var item = pin
          item.content = nil
          return item
        })
    }
  }

  public func presets() async throws -> PresetList {
    calls.append(.presets)
    return try await respond(.presets) { presetList() }
  }

  public func replacePresets(_ request: ReplacePresetsRequest) async throws -> PresetList {
    calls.append(.replacePresets(request))
    return try await respond(.presets) {
      var taken = Set(presetItems.compactMap { Int($0.id.dropFirst("preset-".count)) })
      presetItems = request.items.map { choice in
        let number = (1...).first { !taken.contains($0) } ?? 0
        if choice.id == nil { taken.insert(number) }
        let name = presetModels?.first { $0.id == choice.model }?.name ?? choice.model
        return ModelPreset(
          id: choice.id ?? "preset-\(number)", label: name, detail: name, isDefault: choice.isDefault == true,
          model: choice.model, modelName: name, effort: choice.effort)
      }
      return presetList()
    }
  }

  public func resetPresets() async throws -> PresetList {
    calls.append(.resetPresets)
    return try await respond(.presets) {
      presetItems = configuredPresets
      return presetList()
    }
  }

  private func presetList() -> PresetList {
    guard !presetItems.isEmpty else { return PresetList(items: []) }
    return PresetList(
      items: presetItems, models: presetModels, modelsUnavailable: presetModels == nil ? true : nil,
      efforts: ["low", "medium", "high", "xhigh", "max"])
  }

  public func pin(key: String) async throws -> Pin {
    calls.append(.pin(key: key))
    return try await respond(.pin) {
      guard let pin = pinRecords[key] else { throw notFound("pin not found") }
      return pin
    }
  }

  /// Lists the reply artifacts of the seeded memos, like the server: newest memo first, deleted memos left out.
  public func artifacts(_ query: ListArtifactsQuery) async throws -> ArtifactList {
    calls.append(.artifacts(query))
    return try await respond(.artifacts) {
      let needle = query.q?.lowercased() ?? ""
      let all = memos.values.map(\.memo)
        .filter { !$0.isDeleted }
        .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
        .flatMap { memo in
          memo.replyArtifacts.sorted { $0.assetId < $1.assetId }.compactMap { artifact -> ArtifactItem? in
            // A doc with no format is a factory card: it has no file, so the list leaves it out.
            if artifact.kind == .doc, artifact.format == nil { return nil }
            let headline = memo.summary?.headline
            let title = artifact.title ?? headline
            if !needle.isEmpty,
              !(title?.lowercased().contains(needle) ?? false), !(headline?.lowercased().contains(needle) ?? false)
            {
              return nil
            }
            return ArtifactItem(
              memoId: memo.id, threadId: memo.threadId, assetId: artifact.assetId, kind: artifact.kind,
              format: artifact.format, title: title, threadTitle: memo.threadId.flatMap { threads[$0]?.thread.title },
              createdAt: memo.createdAt, favorite: memo.favorite)
          }
        }
      let start = min(query.cursor.flatMap(Int.init) ?? 0, all.count)
      let end = min(start + (query.limit ?? 30), all.count)
      return ArtifactList(items: Array(all[start..<end]), nextCursor: end < all.count ? String(end) : nil)
    }
  }

  public nonisolated func events() -> AsyncThrowingStream<ServerEvent, any Error> {
    eventStream
  }

  // MARK: Calls

  /// What a scripted call says: see `callScript`.
  public struct CallScript: Sendable {
    public var owner: String
    public var voice: String
    public var activity: String?
    public var delay: Duration

    public init(owner: String, voice: String, activity: String? = nil, delay: Duration = .milliseconds(400)) {
      self.owner = owner
      self.voice = voice
      self.activity = activity
      self.delay = delay
    }
  }

  /// What the next call says and does (see ``callScript``).
  public func setCallScript(_ script: CallScript?) {
    callScript = script
  }

  /// What an ended call's detail answers as its cost.
  public func setCallCost(_ cost: CallCost?) {
    callCost = cost
  }

  /// Stores what a call's detail answers as its speech.
  public func setCallMessages(_ messages: [CallMessage], for id: String) {
    callSpeech[id] = messages
  }

  /// Ends a live call as the server's caps or the provider do, with the event the apps follow.
  public func endCall(id: String, reason: CallEndReason) {
    guard var call = callRecords[id], call.state == .live else { return }
    let ended = now()
    call.state = .ended
    call.endedAt = ended
    call.seconds = max(0, Int(ended.timeIntervalSince(call.startedAt)))
    call.reason = reason
    callRecords[id] = call
    finishEntry(of: call)
    emit(.callUpdated(CallEvent(id: id, state: .ended, reason: reason)))
  }

  // MARK: Helpers

  /// Runs `body` (after any scripted failure), then waits for a gate held on `endpoint` before answering.
  private func respond<T>(_ endpoint: Endpoint, _ body: () throws -> T) async throws -> T {
    let outcome = Result<T, any Error> {
      try failIfScripted(endpoint)
      return try body()
    }
    if var queue = gates[endpoint], !queue.isEmpty {
      let gate = queue.removeFirst()
      gates[endpoint] = queue
      await gate.hold()
    }
    return try outcome.get()
  }

  private func failIfScripted(_ endpoint: Endpoint) throws {
    guard var queue = failures[endpoint], !queue.isEmpty else { return }
    let error = queue.removeFirst()
    failures[endpoint] = queue
    throw error
  }

  /// A memo that names a thread must find it, as on the server. A `transcribe` memo's thread is a transcript, named by its first
  /// memo's id: that memo (live, with a transcript) is promoted by the first continuation (its `threadId` becomes its own id); a
  /// Hermes thread and a transcript never mix (409), a continuation or a deleted memo is no thread (404).
  private func requireThread(_ threadId: String?, mode: MemoMode) throws {
    guard let threadId else { return }
    let head = memos[threadId]?.memo
    let isTranscript = head.map { $0.mode == .transcribe } ?? threads[threadId].map { $0.thread.kind == "transcript" }
    if let isTranscript, isTranscript != (mode == .transcribe) {
      throw APIError.server(status: 409, body: ErrorBody(error: .conflict, message: "thread is of another kind"))
    }
    guard mode == .transcribe, let head else {
      guard threads[threadId] == nil, storedThread(id: threadId) == nil else { return }
      throw notFound("thread \(threadId) not found")
    }
    guard !head.isDeleted, head.threadId == nil || head.threadId == head.id else {
      throw notFound("thread \(threadId) not found")
    }
    guard head.transcript != nil else { throw badState("memo \(threadId) has no transcript yet") }
    memos[threadId]?.memo.threadId = head.id
  }

  private func requireSameThread(_ memo: Memo, _ threadId: String?) throws {
    guard memo.threadId != threadId else { return }
    throw APIError.server(
      status: 409, body: ErrorBody(error: .conflict, message: "memo already exists with another thread"))
  }

  /// Files a new memo under its thread (its transcript becomes a user message) and moves the thread, as `act` does on the server.
  private func attach(_ memo: Memo) {
    guard let threadId = memo.threadId, var detail = threads[threadId] else { return }
    detail.memos.append(memo)
    if let transcript = memo.transcript {
      detail.messages.append(
        ThreadMessage(memoId: memo.id, role: .user, content: transcript, createdAt: memo.createdAt))
    }
    detail.thread.updatedAt = memo.updatedAt
    detail.thread.lastMemoId = memo.id
    threads[threadId] = detail
  }

  private func store(_ detail: MemoDetail) {
    memos[detail.id] = detail
  }

  /// The server's purger: a memo deleted longer ago than `purgeWindow` is gone.
  private func purgeExpired() {
    let cutoff = now()
    for (id, detail) in memos {
      if let purgeAt = detail.memo.purgeAt, purgeAt <= cutoff { memos[id] = nil }
    }
  }

  /// The line of a memo of pictures alone, as the server words it in English.
  static let picturesOnlyText = "Take a look at the picture."

  /// The pictures a memo names, as the server keeps them: at most six, Hermes modes only, and every reference must be an upload (else
  /// a 422 `unknown_image` naming them). Repeats count once.
  private func storedImages(_ refs: [String]?, mode: MemoMode) throws -> [MemoImage] {
    var unique: [String] = []
    for ref in refs ?? [] where !unique.contains(ref) { unique.append(ref) }
    guard !unique.isEmpty else { return [] }
    guard mode != .transcribe, unique.count <= CreateTextMemoRequest.maxImages else {
      throw APIError.server(
        status: 400, body: ErrorBody(error: .badRequest, message: "images: Hermes modes only, at most 6"))
    }
    let unknown = unique.filter { uploads[$0] == nil }
    guard unknown.isEmpty else {
      throw APIError.unknownImages(message: "no upload for \(unknown.joined(separator: ", "))", unknown: unknown)
    }
    return unique.indices.map { MemoImage(index: $0, width: 1600, height: 1067) }
  }

  private func badState(_ message: String) -> APIError {
    .server(status: 409, body: ErrorBody(error: .badState, message: message))
  }

  private func notFound(_ message: String) -> APIError {
    .server(status: 404, body: ErrorBody(error: .notFound, message: message))
  }

  private static func isSet(_ update: FieldUpdate<String>) -> Bool {
    if case .set = update { return true }
    return false
  }
}

// MARK: CallAPI

extension FakeAPIClient: CallAPI {
  /// Answers like the server: one live call at a time (409), a conversation that is not there is a 404, and an offer's call gets an
  /// answer. The fake's conversation of a new call is the call's own id.
  public func setCallsOffered(_ offered: Bool) {
    capabilitiesAnswer.calls = offered
  }

  /// Marks the newest turn of `memoID`'s conversation as come from a factory chat.
  public func markFromChat(memoID: String) throws {
    guard let threadID = memos[memoID]?.memo.threadId, var thread = threads[threadID] ?? storedThread(id: threadID),
      let newest = thread.memos.indices.last
    else { throw notFound("no conversation") }
    let id = thread.memos[newest].id
    let chat = MemoChat(number: 12, message: 1, title: "Ship", url: "https://example.com/chats/12")
    thread.memos[newest].chat = chat
    memos[id]?.memo.chat = chat
    threads[threadID] = thread
  }

  /// Whether the server takes a factory chat as a memo's receiver (`to`).
  public func setChats(_ offered: Bool) {
    capabilitiesAnswer.chats = offered
  }

  /// The address of the factory's Console the server names; nil for a server that knows none.
  public func setFactory(_ address: String?) {
    capabilitiesAnswer.factory = address
  }

  public func capabilities() async throws -> Capabilities {
    try await respond(.capabilities) { capabilitiesAnswer }
  }

  public func startCall(_ request: StartCallRequest) async throws -> StartCallResponse {
    calls.append(.startCall(request))
    return try await respond(.startCall) {
      guard !callRecords.values.contains(where: { $0.state == .live }) else {
        throw APIError.server(status: 409, body: ErrorBody(error: .conflict, message: "a call is already running"))
      }
      if let conversation = request.conversationId, memos[conversation] == nil, threads[conversation] == nil {
        throw notFound("conversation not found")
      }
      let id = UUID().uuidString.lowercased()
      defer { runScript(for: id) }
      let call = VoiceCall(
        id: id, conversationId: request.conversationId ?? id, state: .live,
        language: request.language?.hasPrefix("en") == true ? .en : .de, startedAt: now())
      callRecords[id] = call
      openEntry(of: call)
      emit(.callUpdated(CallEvent(id: id, state: .live)))
      return StartCallResponse(
        call: call, answer: request.offer == nil ? nil : "v=0\r\ns=-\r\nt=0 0\r\n",
        limits: CallLimits(maxSeconds: 1800, idleSeconds: 180))
    }
  }

  public func endCall(id: String) async throws -> VoiceCall {
    calls.append(.endCall(id: id))
    return try await respond(.endCall) {
      guard callRecords[id] != nil else { throw notFound("call not found") }
      endCall(id: id, reason: .client)
      guard let call = callRecords[id] else { throw notFound("call not found") }
      return call
    }
  }

  public func call(id: String) async throws -> CallDetail {
    calls.append(.callDetail(id: id))
    return try await respond(.callDetail) {
      guard let call = callRecords[id] else { throw notFound("call not found") }
      return CallDetail(
        call: call, messages: callSpeech[id] ?? [], cost: call.state == .ended ? callCost : nil)
    }
  }
}

// MARK: A call in its conversation

extension FakeAPIClient {
  /// The call is one entry of its conversation, a memo of kind `call` with the call's id, headlined "Anruf läuft", as the
  /// server stores it.
  fileprivate func openEntry(of call: VoiceCall) {
    let memoID = call.id
    let timestamp = call.startedAt
    let memo = Memo(
      id: memoID, mode: .hermes, device: deviceID, startedAt: timestamp, state: .notified,
      summary: MemoSummary(headline: "Anruf läuft", detail: "", spoken: ""), threadId: call.conversationId,
      kind: "call",
      createdAt: timestamp, updatedAt: timestamp)
    memos[memoID] = MemoDetail(memo: memo, steps: [])
    if var thread = threads[call.conversationId] {
      thread.memos.append(memo)
      thread.thread.updatedAt = timestamp
      thread.thread.lastMemoId = memoID
      threads[call.conversationId] = thread
    } else {
      threads[call.conversationId] = ThreadDetail(
        thread: MemoThread(
          id: call.conversationId, kind: "hermes", title: "Anruf", createdAt: timestamp, updatedAt: timestamp,
          lastMemoId: memoID),
        memos: [memo], messages: [])
    }
  }

  /// The hang-up: the entry gets its length and the call's own speech joins the conversation as user and assistant messages.
  fileprivate func finishEntry(of call: VoiceCall) {
    let memoID = call.id
    let seconds = call.seconds ?? 0
    let headline = "Anruf, \(seconds / 60):\(String(format: "%02d", seconds % 60)) Min."
    memos[memoID]?.memo.summary = MemoSummary(headline: headline, detail: "", spoken: "")
    guard var thread = threads[call.conversationId] else { return }
    if let index = thread.memos.firstIndex(where: { $0.id == memoID }) {
      thread.memos[index].summary = MemoSummary(headline: headline, detail: "", spoken: "")
    }
    let spoken = (callSpeech[call.id] ?? []).map {
      ThreadMessage(
        memoId: memoID, role: $0.role == .owner ? .user : .assistant, content: $0.content, createdAt: $0.createdAt)
    }
    thread.messages = (thread.messages + spoken).sorted { $0.createdAt < $1.createdAt }
    threads[call.conversationId] = thread
  }

  /// A scripted call: after its delay the owner's sentence and the voice's answer are stored and `call.updated` carries the line
  /// of what Hermes does (the event is what makes an app read the speech).
  fileprivate func runScript(for id: String) {
    guard let script = callScript, let call = callRecords[id] else { return }
    Task { await play(script, forCall: id, startedAt: call.startedAt) }
  }

  private func play(_ script: CallScript, forCall id: String, startedAt: Date) async {
    try? await Task.sleep(for: script.delay)
    guard callRecords[id]?.state == .live else { return }
    callSpeech[id] = [
      CallMessage(role: .owner, content: script.owner, createdAt: startedAt.addingTimeInterval(1)),
      CallMessage(role: .voice, content: script.voice, createdAt: startedAt.addingTimeInterval(2)),
    ]
    emit(.callUpdated(CallEvent(id: id, state: .live, activity: script.activity, tasks: 1)))
  }
}
