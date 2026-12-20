import Foundation
import Testing

@testable import IrisCore

@Suite("FakeAPIClient")
struct FakeAPIClientTests {
  private let started = Date(timeIntervalSince1970: 1_773_480_000)

  private func create(_ fake: FakeAPIClient, id: String = "m1") async throws -> Memo {
    try await fake.createMemo(CreateMemoRequest(id: id, mode: .hermes, startedAt: started))
  }

  @Test("createMemo is idempotent and the call log records everything")
  func createIsIdempotent() async throws {
    let fake = FakeAPIClient(deviceID: "iphone", now: { Date(timeIntervalSince1970: 1_773_480_001) })
    let first = try await create(fake)
    let second = try await create(fake)

    #expect(first == second)
    #expect(first.state == .receiving)
    #expect(first.device == "iphone")
    #expect(await fake.calls.count == 2)
  }

  @Test("createTextMemo creates a transcribed typed memo, idempotent for the same body, 409 for another")
  func textMemo() async throws {
    let fake = FakeAPIClient()
    let request = CreateTextMemoRequest(id: "t1", mode: .hermes, startedAt: started, text: "  kauf Milch \n")
    let memo = try await fake.createTextMemo(request)
    #expect(memo.state == .transcribed)
    #expect(memo.transcript == "kauf Milch")
    #expect(memo.isTyped)
    #expect(try await fake.createTextMemo(request) == memo)
    #expect(await fake.calls.last == .createTextMemo(request))

    var other = request
    other.text = "etwas anderes"
    await #expect(throws: APIError.self) { try await fake.createTextMemo(other) }
  }

  @Test("pictures: the same bytes answer the same reference, a typed memo names them, an unknown one is a 422")
  func pictures() async throws {
    let fake = FakeAPIClient()
    let first = try await fake.uploadImage(data: Data([1, 2, 3]), contentType: "image/jpeg")
    #expect(try await fake.uploadImage(data: Data([1, 2, 3]), contentType: "image/jpeg") == first)
    let second = try await fake.uploadImage(data: Data([4]), contentType: "image/jpeg")
    #expect(first.ref != second.ref)

    // Pictures alone are a memo; its text is the line the server sends Hermes.
    let alone = try await fake.createTextMemo(
      CreateTextMemoRequest(id: "p1", mode: .hermes, startedAt: started, text: "", images: [first.ref, second.ref]))
    #expect(alone.images.map(\.index) == [0, 1])
    #expect(alone.transcript == "Take a look at the picture.")
    #expect(
      try await fake.createTextMemo(
        CreateTextMemoRequest(id: "p1", mode: .hermes, startedAt: started, text: "", images: [first.ref, second.ref]))
        == alone, "a replay is the same memo")

    await #expect(
      throws: APIError.unknownImages(message: "no upload for iris-image:nope", unknown: ["iris-image:nope"])
    ) {
      try await fake.createTextMemo(
        CreateTextMemoRequest(id: "p2", mode: .hermes, startedAt: started, text: "x", images: ["iris-image:nope"]))
    }
    await #expect(throws: APIError.self) {
      try await fake.createTextMemo(
        CreateTextMemoRequest(id: "p3", mode: .transcribe, startedAt: started, text: "x", images: [first.ref]))
    }
    await #expect(throws: APIError.self) {
      try await fake.createTextMemo(CreateTextMemoRequest(id: "p4", mode: .hermes, startedAt: started, text: ""))
    }
  }

  @Test("a take's complete names its pictures")
  func completeWithPictures() async throws {
    let fake = FakeAPIClient()
    let picture = try await fake.uploadImage(data: Data([9]), contentType: "image/jpeg")
    _ = try await create(fake)
    try await fake.uploadSegment(memoID: "m1", index: 0, data: Data([1]))
    let memo = try await fake.completeMemo(
      id: "m1", request: CompleteMemoRequest(segmentCount: 1, images: [picture.ref]))
    #expect(memo.images == [MemoImage(index: 0, width: 1600, height: 1067)])
  }

  @Test("createTextMemo counts Unicode code points, not Characters")
  func textMemoCodePoints() async throws {
    let fake = FakeAPIClient()
    // A family emoji is one Character but five code points.
    let family = "👨‍👩‍👧"
    let fits = String(repeating: family, count: CreateTextMemoRequest.maxTextCharacters / 5)
    _ = try await fake.createTextMemo(CreateTextMemoRequest(id: "t3", mode: .hermes, startedAt: started, text: fits))
    await #expect(throws: APIError.self) {
      try await fake.createTextMemo(
        CreateTextMemoRequest(id: "t4", mode: .hermes, startedAt: started, text: fits + family))
    }
  }

  @Test("createTextMemo rejects empty and oversized text with a 400")
  func textMemoValidation() async throws {
    let fake = FakeAPIClient()
    for text in ["", "  \n ", String(repeating: "x", count: CreateTextMemoRequest.maxTextCharacters + 1)] {
      await #expect(throws: APIError.self) {
        try await fake.createTextMemo(CreateTextMemoRequest(id: "t2", mode: .hermes, startedAt: started, text: text))
      }
    }
  }

  private func seededThread(_ fake: FakeAPIClient, id: String = "t1", kind: String = "hermes") async -> MemoThread {
    let thread = MemoThread(id: id, kind: kind, title: "earlier", createdAt: started, updatedAt: started)
    await fake.seed(ThreadDetail(thread: thread, memos: [], messages: []))
    return thread
  }

  @Test("A transcribe memo continues a transcript: the first part is promoted, the kinds never mix")
  func transcriptContinuation() async throws {
    let fake = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_773_480_100) })
    _ = try await fake.createTextMemo(
      CreateTextMemoRequest(id: "a", mode: .transcribe, startedAt: started, text: "one"))
    #expect(try await fake.memo(id: "a").memo.threadId == nil)

    let part = try await fake.createMemo(
      CreateMemoRequest(id: "b", mode: .transcribe, startedAt: started, threadId: "a"))
    #expect(part.threadId == "a" && part.isTranscriptPart)
    #expect(try await fake.memo(id: "a").memo.threadId == "a", "promoted by the first continuation")
    let detail = try await fake.thread(id: "a")
    #expect(detail.thread.kind == "transcript")
    #expect(detail.memos.map(\.id) == ["a", "b"])

    // A Hermes memo cannot join a transcript, and a transcribe memo cannot join a Hermes thread or a continuation.
    await #expect(throws: APIError.self) {
      try await fake.createMemo(CreateMemoRequest(id: "c", mode: .hermes, startedAt: started, threadId: "a"))
    }
    await #expect(throws: APIError.self) {
      try await fake.createMemo(CreateMemoRequest(id: "d", mode: .transcribe, startedAt: started, threadId: "b"))
    }
    _ = try await fake.createTextMemo(CreateTextMemoRequest(id: "h", mode: .hermes, startedAt: started, text: "ask"))
    await #expect(throws: APIError.self) {
      try await fake.createMemo(CreateMemoRequest(id: "e", mode: .transcribe, startedAt: started, threadId: "h"))
    }
  }

  @Test("A memo that continues a thread files itself there and moves the thread; an unknown thread is a 404")
  func continuesThread() async throws {
    let fake = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_773_480_100) })
    await #expect(throws: APIError.self) {
      try await fake.createTextMemo(
        CreateTextMemoRequest(id: "m1", mode: .hermes, startedAt: started, text: "hi", threadId: "nope"))
    }
    #expect(await fake.memos["m1"] == nil)

    _ = await seededThread(fake)
    let memo = try await fake.createTextMemo(
      CreateTextMemoRequest(id: "m1", mode: .hermes, startedAt: started, text: "hi", threadId: "t1"))
    #expect(memo.threadId == "t1")
    let detail = try await fake.thread(id: "t1")
    #expect(detail.memos.map(\.id) == ["m1"])
    #expect(detail.messages.map(\.memoId) == ["m1"])
    #expect(detail.messages.map(\.content) == ["hi"])
    #expect(detail.thread.lastMemoId == "m1")
    #expect(detail.thread.updatedAt == Date(timeIntervalSince1970: 1_773_480_100))

    let recorded = try await fake.createMemo(
      CreateMemoRequest(id: "m2", mode: .hermes, startedAt: started, threadId: "t1"))
    #expect(recorded.threadId == "t1")
    #expect(try await fake.thread(id: "t1").memos.map(\.id) == ["m1", "m2"])
  }

  @Test("A replay with another thread is a 409")
  func replayWithAnotherThread() async throws {
    let fake = FakeAPIClient()
    _ = await seededThread(fake)
    _ = await seededThread(fake, id: "t2")
    let request = CreateMemoRequest(id: "m1", mode: .hermes, startedAt: started, threadId: "t1")
    let first = try await fake.createMemo(request)
    #expect(try await fake.createMemo(request) == first)

    var other = request
    other.threadId = "t2"
    await #expect(throws: APIError.self) { try await fake.createMemo(other) }
    other.threadId = nil
    await #expect(throws: APIError.self) { try await fake.createMemo(other) }
  }

  @Test("listThreads pages newest update first; an unknown thread is a 404")
  func threadList() async throws {
    let fake = FakeAPIClient()
    for index in 0..<3 {
      var thread = await seededThread(fake, id: "t\(index)")
      thread.updatedAt = Date(timeIntervalSince1970: 1_773_480_000 + Double(index))
      await fake.seed(ThreadDetail(thread: thread, memos: [], messages: []))
    }
    let first = try await fake.listThreads(ListThreadsQuery(limit: 2))
    #expect(first.items.map(\.id) == ["t2", "t1"])
    let second = try await fake.listThreads(ListThreadsQuery(limit: 2, cursor: first.nextCursor))
    #expect(second.items.map(\.id) == ["t0"])
    #expect(second.nextCursor == nil)
    await #expect(throws: APIError.self) { try await fake.thread(id: "nope") }
    #expect(await fake.calls.last == .thread(id: "nope"))
  }

  @Test("complete reports missing segments, then succeeds once they are uploaded")
  func completeFlow() async throws {
    let fake = FakeAPIClient()
    _ = try await create(fake)
    try await fake.uploadSegment(memoID: "m1", index: 0, data: Data([1]))
    try await fake.uploadSegment(memoID: "m1", index: 2, data: Data([3]))

    await #expect(throws: APIError.missingSegments(message: "segments missing: 1", missing: [1])) {
      try await fake.completeMemo(id: "m1", request: CompleteMemoRequest(segmentCount: 3))
    }

    try await fake.uploadSegment(memoID: "m1", index: 1, data: Data([2]))
    let memo = try await fake.completeMemo(id: "m1", request: CompleteMemoRequest(segmentCount: 3))
    #expect(memo.state == .received)
    #expect(memo.segmentCount == 3)
    #expect(await fake.calls.last == .completeMemo(id: "m1", request: CompleteMemoRequest(segmentCount: 3)))
  }

  @Test("Scripted failures are consumed one per call")
  func scriptedFailures() async throws {
    let fake = FakeAPIClient()
    await fake.enqueueFailure(.transport(.timedOut), for: .createMemo)
    await fake.enqueueFailure(.unauthorized, for: .createMemo)

    await #expect(throws: APIError.transport(.timedOut)) { try await create(fake) }
    await #expect(throws: APIError.unauthorized) { try await create(fake) }
    #expect(try await create(fake).id == "m1")
  }

  @Test("Unknown memos answer 404")
  func notFound() async {
    let fake = FakeAPIClient()
    await #expect(throws: APIError.server(status: 404, body: ErrorBody(error: .notFound, message: "memo not found"))) {
      try await fake.memo(id: "nope")
    }
  }

  @Test("result answers from the memo state unless results are scripted")
  func results() async throws {
    let fake = FakeAPIClient()
    let memo = try await create(fake)
    var done = memo
    done.state = .notified

    guard case .pending = try await fake.result(id: "m1", query: MemoResultQuery(wait: 1)) else {
      Issue.record("a receiving memo is pending")
      return
    }
    await fake.enqueueResults([.ready(done)], for: "m1")
    #expect(try await fake.result(id: "m1", query: MemoResultQuery()) == .ready(done))
  }

  @Test("retry from summarize works on a notified memo whose summarize step failed, and on nothing else")
  func retrySummarizeOnNotified() async throws {
    let fake = FakeAPIClient()
    var memo = try await create(fake)
    memo.state = .notified
    let failedSummarize = StepEntry(
      step: .summarize, status: .failed, startedAt: started, finishedAt: started, error: "402", attempts: 3)
    await fake.seed(MemoDetail(memo: memo, steps: [failedSummarize]))

    await #expect(throws: APIError.self) {
      try await fake.retryMemo(id: "m1", request: RetryMemoRequest(from: .act))
    }
    let retried = try await fake.retryMemo(id: "m1", request: RetryMemoRequest(from: .summarize))
    #expect(retried.state == .acted)
    #expect(try await fake.memo(id: "m1").steps.isEmpty)

    memo.state = .notified
    await fake.seed(MemoDetail(memo: memo, steps: []))
    await #expect(throws: APIError.self) {
      try await fake.retryMemo(id: "m1", request: RetryMemoRequest(from: .summarize))
    }
  }

  @Test("stats answers the scripted value, records the query and can be scripted to fail")
  func stats() async throws {
    let fake = FakeAPIClient()
    let scripted = Stats(days: 7, from: "2026-03-08", to: "2026-03-14")
    await fake.setStats(scripted)
    #expect(try await fake.stats(StatsQuery(days: 7)) == scripted)
    #expect(await fake.calls.last == .stats(StatsQuery(days: 7)))

    await fake.enqueueFailure(.unexpectedStatus(500), for: .stats)
    await #expect(throws: APIError.unexpectedStatus(500)) { try await fake.stats(StatsQuery()) }
  }

  @Test("list pages newest first with a cursor")
  func listing() async throws {
    let fake = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_773_480_100) })
    for id in ["a", "b", "c"] { _ = try await create(fake, id: id) }

    let first = try await fake.listMemos(ListMemosQuery(limit: 2))
    #expect(first.items.count == 2)
    #expect(first.nextCursor == "2")
    let second = try await fake.listMemos(ListMemosQuery(limit: 2, cursor: first.nextCursor))
    #expect(second.items.count == 1)
    #expect(second.nextCursor == nil)
  }

  @Test("list searches and never pins")
  func searching() async throws {
    let fake = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_773_480_100) })
    for id in ["a", "b"] { _ = try await create(fake, id: id) }
    #expect(try await fake.listMemos(ListMemosQuery()).items.map(\.id).sorted() == ["a", "b"])
    #expect(try await fake.listMemos(ListMemosQuery(q: "nichts-davon")).items.isEmpty)
  }

  @Test("emit feeds the events stream")
  func eventStream() async throws {
    let fake = FakeAPIClient()
    fake.emit(.ready)
    fake.finishEvents()
    var received: [ServerEvent] = []
    for try await event in fake.events() { received.append(event) }
    #expect(received == [.ready])
  }

  // MARK: Flags, delete and restore

  private func seedMemo(
    _ fake: FakeAPIClient, id: String, state: MemoState = .notified, createdAt: TimeInterval = 1_773_480_000,
    threadId: String? = nil, kind: String? = nil, transcript: String? = nil
  ) async {
    let date = Date(timeIntervalSince1970: createdAt)
    let memo = Memo(
      id: id, mode: .hermes, device: "fake-device", startedAt: date, state: state, transcript: transcript,
      threadId: threadId, kind: kind, createdAt: date, updatedAt: date)
    await fake.seed(MemoDetail(memo: memo, steps: []))
  }

  private func listedIDs(_ fake: FakeAPIClient, _ query: ListMemosQuery = ListMemosQuery()) async throws -> [String] {
    try await fake.listMemos(query).items.map(\.id)
  }

  @Test("setFlags sets only the given flags, and 400s for none")
  func setFlags() async throws {
    let fake = FakeAPIClient()
    await seedMemo(fake, id: "m1")
    let memo = try await fake.setFlags(id: "m1", done: true, favorite: nil, archived: nil)
    #expect(memo.done && !memo.favorite && !memo.archived)
    let both = try await fake.setFlags(id: "m1", done: nil, favorite: true, archived: true)
    #expect(both.done && both.favorite && both.archived)
    #expect(await fake.calls.last == .setFlags(id: "m1", done: nil, favorite: true, archived: true))

    await #expect(throws: APIError.self) { try await fake.setFlags(id: "m1", done: nil, favorite: nil, archived: nil) }
    await #expect(throws: APIError.self) {
      try await fake.setFlags(id: "nope", done: true, favorite: nil, archived: nil)
    }
  }

  @Test("deleteMemo soft-deletes a settled memo, is repeatable, and refuses one that is still running")
  func deleteMemo() async throws {
    let fake = FakeAPIClient(now: { Date(timeIntervalSince1970: 1_773_480_100) })
    await seedMemo(fake, id: "m1")
    await seedMemo(fake, id: "running", state: .routed)
    let deleted = try await fake.deleteMemo(id: "m1")
    #expect(deleted.deletedAt == Date(timeIntervalSince1970: 1_773_480_100))
    #expect(deleted.purgeAt == deleted.deletedAt?.addingTimeInterval(FakeAPIClient.purgeWindow))
    #expect(try await fake.deleteMemo(id: "m1") == deleted)

    await #expect(throws: APIError.self) { try await fake.deleteMemo(id: "running") }
    await #expect(throws: APIError.self) { try await fake.setFlags(id: "m1", done: true, favorite: nil, archived: nil) }
    #expect(try await fake.memo(id: "m1").memo.isDeleted)
  }

  @Test("restoreMemo undoes a delete, 409s when not deleted and 404s once the purge window is over")
  func restoreMemo() async throws {
    let clock = LockedDate(Date(timeIntervalSince1970: 1_773_480_100))
    let fake = FakeAPIClient(now: { clock.value })
    await seedMemo(fake, id: "m1")
    await #expect(throws: APIError.self) { try await fake.restoreMemo(id: "m1") }

    _ = try await fake.deleteMemo(id: "m1")
    let restored = try await fake.restoreMemo(id: "m1")
    #expect(!restored.isDeleted && restored.purgeAt == nil)

    _ = try await fake.deleteMemo(id: "m1")
    clock.advance(FakeAPIClient.purgeWindow)
    await #expect(throws: APIError.self) { try await fake.restoreMemo(id: "m1") }
    await #expect(throws: APIError.self) { try await fake.memo(id: "m1") }
    #expect(await fake.memos["m1"] == nil)
  }

  @Test("listMemos hides deleted and archived memos and filters favorites, archived, kind and thread")
  func listFilters() async throws {
    let fake = FakeAPIClient()
    let kinds: [String: String] = ["task": "task", "note": "Note", "github": "github issue"]
    // "task" and "note" share a session (a conversation); "github" is alone in its own; "plain" shares one with the deleted "gone".
    let threadIDs: [String: String] = ["task": "t1", "note": "t1", "github": "github", "plain": "t2", "gone": "t2"]
    for (index, id) in ["plain", "star", "archived", "gone", "task", "note", "github"].enumerated() {
      await seedMemo(
        fake, id: id, createdAt: 1_773_480_000 + Double(index), threadId: threadIDs[id], kind: kinds[id])
    }
    _ = try await fake.setFlags(id: "star", done: nil, favorite: true, archived: nil)
    _ = try await fake.setFlags(id: "archived", done: nil, favorite: nil, archived: true)
    _ = try await fake.deleteMemo(id: "gone")

    #expect(try await listedIDs(fake) == ["github", "note", "task", "star", "plain"])
    #expect(try await listedIDs(fake, ListMemosQuery(favorite: true)) == ["star"])
    #expect(try await listedIDs(fake, ListMemosQuery(archived: true)) == ["archived"])
    #expect(try await listedIDs(fake, ListMemosQuery(kind: "task")) == ["task"])
    #expect(try await listedIDs(fake, ListMemosQuery(kind: " NOTE ")) == ["note"])
    #expect(try await listedIDs(fake, ListMemosQuery(kind: "github issue")) == ["github"])
    #expect(try await listedIDs(fake, ListMemosQuery(kind: "answer")).isEmpty)
    #expect(try await listedIDs(fake, ListMemosQuery(thread: true)) == ["note", "task"])
  }

  @Test("a collapsed list has one row per conversation: its newest memo, with the conversation, found by any turn")
  func collapsedList() async throws {
    let fake = FakeAPIClient()
    await seedMemo(fake, id: "first", createdAt: 1_773_480_000, threadId: "t1", transcript: "Geschenkideen")
    await seedMemo(fake, id: "alone", createdAt: 1_773_480_001, threadId: "alone")
    await seedMemo(fake, id: "second", createdAt: 1_773_480_002, threadId: "t1", transcript: "Ines ist 164 groß")
    await seedMemo(fake, id: "third", createdAt: 1_773_480_003, threadId: "t1", transcript: "danke")

    let collapsed = try await fake.listMemos(ListMemosQuery(collapse: true)).items
    #expect(collapsed.map(\.id) == ["third", "alone"])
    #expect(collapsed[0].conversation == MemoConversation(id: "first", title: "Geschenkideen", turns: 3))
    #expect(collapsed[1].conversation == nil)
    #expect(try await listedIDs(fake, ListMemosQuery(q: "164", collapse: true)) == ["third"])
    #expect(try await listedIDs(fake, ListMemosQuery(q: "164")) == ["second"])
    #expect(try await listedIDs(fake, ListMemosQuery(thread: true, collapse: true)) == ["third"])
  }

  @Test("a flag, a delete and its undo on a collapsed row reach every turn of the thread")
  func threadScope() async throws {
    let fake = FakeAPIClient()
    await seedMemo(fake, id: "first", createdAt: 1_773_480_000, threadId: "t1")
    await seedMemo(fake, id: "second", createdAt: 1_773_480_001, threadId: "t1")
    await seedMemo(fake, id: "other", createdAt: 1_773_480_002, threadId: "t2")

    _ = try await fake.setFlags(id: "second", done: nil, favorite: true, archived: nil, scope: .thread)
    let flagged = await fake.memos
    #expect(flagged["first"]?.memo.favorite == true && flagged["other"]?.memo.favorite == false)
    #expect(await fake.calls.last == .setFlags(id: "second", done: nil, favorite: true, archived: nil, scope: .thread))

    let deleted = try await fake.deleteMemo(id: "second", scope: .thread)
    #expect(deleted.isDeleted)
    let afterDelete = await fake.memos
    #expect(afterDelete["first"]?.memo.isDeleted == true && afterDelete["other"]?.memo.isDeleted == false)
    #expect(try await fake.listMemos(ListMemosQuery(collapse: true)).items.map(\.id) == ["other"])

    _ = try await fake.restoreMemo(id: "second", scope: .thread)
    #expect(await fake.memos["first"]?.memo.isDeleted == false)
    #expect(try await fake.listMemos(ListMemosQuery(collapse: true)).items.map(\.id) == ["other", "second"])
  }

  @Test("a memo parked at needs_route in an old row is paged like any other, never pinned")
  func oldParkedRowIsPaged() async throws {
    let fake = FakeAPIClient()
    await seedMemo(fake, id: "open", state: .needsRoute, createdAt: 1_773_480_002)
    await seedMemo(fake, id: "done", state: .notified, createdAt: 1_773_480_001)
    #expect(try await listedIDs(fake) == ["open", "done"])
  }

  @Test("a held response applies its effect at once and answers only after the gate opens")
  func heldResponse() async throws {
    let fake = FakeAPIClient()
    _ = try await create(fake)
    _ = try await fake.completeMemo(id: "m1", request: CompleteMemoRequest(segmentCount: 0))
    let gate = await fake.hold(.setFlags)

    let flagged = Task { try await fake.setFlags(id: "m1", done: nil, favorite: true, archived: nil) }
    await gate.waitUntilHeld()
    // The server state moved while the answer is still on its way.
    #expect(try await fake.memo(id: "m1").memo.favorite)

    gate.release()
    #expect(try await flagged.value.favorite)
  }

  @Test("a held failure is thrown only after release, and a gate released early does not block")
  func heldFailureAndEarlyRelease() async throws {
    let fake = FakeAPIClient()
    await fake.enqueueFailure(.unexpectedStatus(500), for: .stats)
    let failing = await fake.hold(.stats)
    let failed = Task { try await fake.stats(StatsQuery()) }
    await failing.waitUntilHeld()
    failing.release()
    await #expect(throws: APIError.self) { try await failed.value }

    let early = await fake.hold(.stats)
    early.release()
    #expect(try await fake.stats(StatsQuery()).days == 30)
  }
}

/// A clock a test moves, readable from the fake's `@Sendable` closure.
private final class LockedDate: @unchecked Sendable {
  private let lock = NSLock()
  private var date: Date

  init(_ date: Date) { self.date = date }

  var value: Date { lock.withLock { date } }

  func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

@Suite("FakeAPIClient pipeline")
struct FakeAPIClientPipelineTests {
  private let started = Date(timeIntervalSince1970: 1_773_480_000)

  @Test("advance moves a memo and its thread through the pipeline and emits the events")
  func advanceFollowsThePipeline() async throws {
    let fake = FakeAPIClient()
    await fake.seed(
      ThreadDetail(
        thread: MemoThread(id: "t1", kind: "hermes", title: "Thread", createdAt: started, updatedAt: started),
        memos: [], messages: []))
    _ = try await fake.createMemo(CreateMemoRequest(id: "m1", mode: .hermes, startedAt: started, threadId: "t1"))
    var events = fake.events().makeAsyncIterator()

    try await fake.advance("m1", to: .transcribed, transcript: "hello there")
    try await fake.advance("m1", to: .notified, replyText: "hi")

    let memo = try await fake.memo(id: "m1").memo
    #expect(memo.state == .notified)
    #expect(memo.transcript == "hello there")
    #expect(memo.replyText == "hi")
    let thread = try await fake.thread(id: "t1")
    #expect(thread.messages.map(\.role) == [.user, .assistant])
    #expect(thread.messages.map(\.content) == ["hello there", "hi"])
    #expect(thread.memos.first?.state == .notified)

    var names: [String] = []
    while let event = try await events.next() {
      switch event {
      case .memoUpdated(let update): names.append("updated:\(update.state.rawValue)")
      case .memoDone(let update):
        names.append("done:\(update.state.rawValue)")
      case .ready, .memoDelta, .memoActivity, .askUpdated, .pinUpdated, .threadUpdated, .callUpdated: continue
      }
      if names.last == "done:notified" { break }
    }
    #expect(names == ["updated:transcribed", "updated:notified", "done:notified"])
  }

  @Test("advance on an unknown memo is a 404")
  func advanceUnknown() async {
    let fake = FakeAPIClient()
    await #expect(throws: APIError.self) { try await fake.advance("nope", to: .notified) }
  }

  @Test("A thread nobody seeded is built from the stored memos that name it, and a continuation lands in it")
  func storedThread() async throws {
    let fake = FakeAPIClient(now: { ConversationFixtures.now })
    await #expect(throws: APIError.self) { try await fake.thread(id: "m1") }

    let first = ConversationFixtures.memo("m1", transcript: "first question", reply: "first answer", threadId: "m1")
    await fake.seed(MemoDetail(memo: first, steps: []))
    let detail = try await fake.thread(id: "m1")
    #expect(detail.thread.id == "m1")
    #expect(detail.thread.title == "first question")
    #expect(detail.memos.map(\.id) == ["m1"])
    #expect(detail.messages.map(\.role) == [.user, .assistant])
    #expect(detail.messages.map(\.content) == ["first question", "first answer"])

    let reply = try await fake.createTextMemo(
      CreateTextMemoRequest(id: "m2", mode: .hermes, startedAt: started, text: "and then?", threadId: "m1"))
    #expect(reply.threadId == "m1")
    let continued = try await fake.thread(id: "m1")
    #expect(continued.memos.map(\.id) == ["m1", "m2"])
    #expect(continued.messages.last?.content == "and then?")
    #expect(continued.thread.lastMemoId == "m2")
  }
}
