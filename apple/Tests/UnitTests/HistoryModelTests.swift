import Foundation
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("HistoryModel")
struct HistoryModelTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  let model: HistoryModel

  init() {
    model = HistoryModel(client: client)
  }

  private func seed(_ memos: Memo...) async {
    for memo in memos { await client.seed(MemoFactory.detail(memo)) }
  }

  private var ids: [String] { model.memos.map(\.id) }

  private func serverFlags(_ id: String) async throws -> Memo {
    try await client.memo(id: id).memo
  }

  @Test("a continued conversation is one row: its newest memo, under the first turn's id, with its title")
  func conversationIsOneRow() async {
    await seed(
      MemoFactory.memo("a", age: 30, mode: .transcribe, transcript: "Tomaten", threadId: "a"),
      MemoFactory.memo("b", age: 20, mode: .transcribe, threadId: "a"),
      MemoFactory.memo("c", age: 10, mode: .transcribe),
      MemoFactory.memo("d", age: 5, threadId: "d"))
    await model.load()

    #expect(model.memoIDs == ["d", "c", "b"])
    #expect(model.listedMemos.map(\.id) == ["d", "c", "b"], "the Mac panel's recent list reads the same rows")
    let row = model.memos[2]
    #expect(row.rowID == "a" && row.listHeadline == "Tomaten" && row.conversation?.turns == 2)
    #expect(
      model.row(for: MemoFactory.memo("a", mode: .transcribe, threadId: "a"))?.id == "b",
      "the open first memo finds its row")
  }

  @Test("a call titled after the hang-up renames the conversation it began, under a newer turn's row")
  func callTitleRenamesConversation() async {
    func call(headline: String) -> Memo {
      let summary = MemoSummary(headline: headline, detail: "d", spoken: "s")
      return MemoFactory.memo("a", age: 30, summary: summary, kind: "call", threadId: "a")
    }
    await seed(call(headline: "Anruf, 2:15 Min."), MemoFactory.memo("b", age: 20, threadId: "a"))
    await model.load()

    await client.seed(MemoFactory.detail(call(headline: "Blumentöpfe umziehen")))
    await model.handle(.memoUpdated(MemoEvent(id: "a", state: .notified, at: MemoFactory.now)))

    #expect(model.memoIDs == ["b"])
    #expect(model.memos[0].listHeadline == "Blumentöpfe umziehen")
  }

  @Test("a search finds a conversation by a turn that is not its newest, as the one row")
  func searchFindsConversation() async {
    await seed(
      MemoFactory.memo("a", age: 30, mode: .transcribe, transcript: "Tomaten", threadId: "a"),
      MemoFactory.memo("b", age: 20, mode: .transcribe, transcript: "Hafermilch", threadId: "a"),
      MemoFactory.memo("c", age: 10, mode: .transcribe, transcript: "danke", threadId: "a"))
    model.filters.searchText = "Hafermilch"
    await model.load()
    #expect(model.memoIDs == ["c"])
  }

  @Test("a reply into a listed conversation keeps the row count and lifts the row to the top")
  func replyLiftsConversation() async {
    await seed(
      MemoFactory.memo("a", age: 30, threadId: "a"), MemoFactory.memo("x", age: 20, threadId: "x"),
      MemoFactory.memo("b", age: 25, threadId: "a"))
    await model.load()
    #expect(model.memoIDs == ["x", "b"])

    let reply = MemoFactory.memo("c", age: 0, state: .acted, threadId: "a")
    await client.seed(MemoFactory.detail(reply))
    await model.handle(.memoUpdated(MemoEvent(id: "c", state: .acted, at: MemoFactory.now)))

    #expect(model.memoIDs == ["c", "x"], "one row per conversation, the one that got the reply first")
    let row = model.memos[0]
    #expect(
      row.state == .acted && row.rowID == "a" && row.conversation?.turns == 3,
      "the newest turn's state, the thread's id")
    #expect(model.sections.flatMap(\.memos).count == 2)
  }

  @Test("a conversation row's Copy that cannot read the thread copies nothing and says so, never one part")
  func conversationCopyNeedsEveryPart() async {
    let pasteboard = FakePasteboard()
    let copying = HistoryModel(client: client, pasteboard: pasteboard)
    await seed(
      MemoFactory.memo("a", age: 30, mode: .transcribe, transcript: "One.", threadId: "a"),
      MemoFactory.memo("b", age: 10, mode: .transcribe, transcript: "Two.", threadId: "a"))
    await copying.load()
    let row = copying.memos[0]
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .thread)
    await copying.copyTranscript(of: row)?.value
    #expect(pasteboard.copied.isEmpty && copying.toast?.kind == .error)

    await copying.copyTranscript(of: row)?.value
    #expect(pasteboard.copied == ["One.\n\nTwo."])
  }

  @Test(
    "the row glyph's Copy says whether the text reached the pasteboard, so its checkmark never confirms a failed read")
  func rowCopyReportsTheOutcome() async {
    let pasteboard = FakePasteboard()
    let copying = HistoryModel(client: client, pasteboard: pasteboard)
    await seed(
      MemoFactory.memo("a", age: 30, mode: .transcribe, transcript: "One.", threadId: "a"),
      MemoFactory.memo("b", age: 10, mode: .transcribe, transcript: "Two.", threadId: "a"))
    await copying.load()
    let row = copying.memos[0]
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .thread)
    #expect(await copying.copyTranscriptAndWait(of: row) == false)
    #expect(pasteboard.copied.isEmpty)

    #expect(await copying.copyTranscriptAndWait(of: row))
    #expect(pasteboard.copied == ["One.\n\nTwo."])
    #expect(await copying.copyTranscriptAndWait(of: MemoFactory.memo("c", transcript: "  ")) == false)
  }

  @Test("a page that brings a conversation's row replaces the stand-in older turn the list held for it")
  func pageReplacesStandIn() async {
    for index in 1...51 { await seed(MemoFactory.memo("s\(index)", age: Double(index), threadId: "s\(index)")) }
    await seed(MemoFactory.memo("a", age: 300, threadId: "t"), MemoFactory.memo("b", age: 290, threadId: "t"))
    await model.load()
    #expect(model.memos.count == 50)
    model.insert(MemoFactory.memo("a", age: 300, threadId: "t"))
    let last = model.memos[model.memos.count - 1]
    #expect(last.id == "a")

    await model.loadMoreIfNeeded(current: last)
    #expect(model.memos.count == 52)
    #expect(model.memos.filter { $0.threadId == "t" }.map(\.id) == ["b"], "one row per conversation")
  }

  @Test("a row's own newest turn deleted alone reloads the list instead of dropping the conversation")
  func deletedNewestTurnReloads() async throws {
    await seed(MemoFactory.memo("a", age: 30, threadId: "t"), MemoFactory.memo("b", age: 10, threadId: "t"))
    await model.load()
    #expect(model.memoIDs == ["b"])

    _ = try await client.deleteMemo(id: "b")
    await model.handle(.memoUpdated(MemoEvent(id: "b", state: .notified, at: MemoFactory.now)))
    #expect(model.memoIDs == ["a"] && model.memos[0].conversation == nil, "the earlier turn is a row of its own again")
  }

  @Test("a turn another device adds moves the thread's activity, which the open conversation reloads on")
  func threadActivityMovesOnANewTurn() async {
    await seed(MemoFactory.memo("a", age: 30, threadId: "t"), MemoFactory.memo("b", age: 20, threadId: "t"))
    await model.load()
    // The row's own memo has had events: a sum of revision and turns would cancel against the joining turn's single event.
    await model.handle(.memoUpdated(MemoEvent(id: "b", state: .notified, at: MemoFactory.now)))
    await model.handle(.memoUpdated(MemoEvent(id: "b", state: .notified, at: MemoFactory.now)))
    let before = model.threadActivity("t")
    #expect(before != 0)

    await seed(MemoFactory.memo("c", age: 1, threadId: "t"))
    await model.handle(.memoUpdated(MemoEvent(id: "c", state: .notified, at: MemoFactory.now)))
    #expect(model.memoIDs == ["c"], "still one row")
    #expect(model.threadActivity("t") != before)
    #expect(model.threadActivity("other") == 0)
  }

  @Test("an event for the newest turn keeps the row's thread-wide star")
  func eventKeepsAggregateStar() async {
    await seed(
      MemoFactory.memo("a", age: 30, favorite: true, threadId: "t"), MemoFactory.memo("b", age: 10, threadId: "t"))
    await model.load()
    #expect(model.memos.first?.favorite == true)

    await model.handle(.memoUpdated(MemoEvent(id: "b", state: .notified, at: MemoFactory.now)))
    #expect(
      model.memoIDs == ["b"] && model.memos[0].favorite, "the server's list decides: an older turn holds the star")
  }

  @Test("a flag, delete and undo on a conversation row reach every turn")
  func conversationRowActions() async throws {
    await seed(MemoFactory.memo("a", age: 30, threadId: "a"), MemoFactory.memo("b", age: 10, threadId: "a"))
    await model.load()
    let row = try #require(model.memos.first)

    await model.toggleFavorite(row)
    #expect(try await serverFlags("a").favorite)
    #expect(try await serverFlags("b").favorite)
    #expect(model.memos.first?.favorite == true && model.memos.first?.conversation?.turns == 2)

    await model.delete(model.memos[0])
    #expect(model.memos.isEmpty)
    #expect(try await serverFlags("a").isDeleted)
    #expect(try await serverFlags("b").isDeleted)

    await model.undoDelete()
    #expect(model.memoIDs == ["b"] && model.memos[0].conversation?.turns == 2)
    #expect(try await !serverFlags("a").isDeleted)
  }

  @Test("a transcript's revision moves with any of its parts and with a new one joining")
  func transcriptRevision() async {
    await seed(
      MemoFactory.memo("a", age: 30, mode: .transcribe, threadId: "a"),
      MemoFactory.memo("b", age: 20, mode: .transcribe, threadId: "a"))
    await model.load()
    let first = MemoFactory.memo("a", mode: .transcribe, threadId: "a")
    let before = model.transcriptRevision(of: first)

    await model.handle(.memoUpdated(MemoEvent(id: "b", state: .notified, at: MemoFactory.now)))
    #expect(model.transcriptRevision(of: first) != before)
  }

  // MARK: Live events

  @Test("liveEvents multicasts ready, delta and activity, and nothing else; a finished stream is forgotten")
  func liveEvents() async throws {
    var first: AsyncStream<ServerEvent>? = model.liveEvents()
    var second: AsyncStream<ServerEvent>? = model.liveEvents()
    #expect(model.liveStreamCount == 2)
    let delta = ServerEvent.memoDelta(MemoDelta(id: "m", attempt: 1, seq: 1, text: "Hi"))
    let activity = ServerEvent.memoActivity(MemoActivity(id: "m", attempt: 1, tool: "web"))

    await model.handle(.ready)
    await model.handle(activity)
    await model.handle(delta)
    await model.handle(.memoDone(MemoEvent(id: "m", state: .notified, at: MemoFactory.now)))

    var iterators = try [#require(first).makeAsyncIterator(), #require(second).makeAsyncIterator()]
    for index in iterators.indices {
      var received: [ServerEvent] = []
      for _ in 0..<3 { if let event = await iterators[index].next() { received.append(event) } }
      #expect(received == [.ready, activity, delta])
    }

    // A stream the consumer let go of is removed.
    iterators = []
    first = nil
    second = nil
    for _ in 0..<100 where model.liveStreamCount > 0 { await Task.yield() }
    #expect(model.liveStreamCount == 0)
  }

  // MARK: Loading

  @Test("paging appends the next page without repeating a memo")
  func pagingDedupes() async {
    let page = HistoryFilters.pageSize
    for index in 0..<page + 4 { await seed(MemoFactory.memo("m\(index)", age: Double(index))) }
    await model.load()
    #expect(model.items.count == page)

    // A memo that arrives after the first page shows up once on page two.
    await seed(MemoFactory.memo("late", age: Double(page + 2) + 0.5))
    await model.loadMoreIfNeeded(current: model.items[page - 1])

    #expect(ids.count == page + 5)
    #expect(Set(ids).count == ids.count)
  }

  @Test("a reload keeps the older pages already loaded, and a quiet one that fails says nothing")
  func reloadKeepsLoadedPages() async {
    let page = HistoryFilters.pageSize
    for index in 0..<page + 4 { await seed(MemoFactory.memo("m\(index)", age: Double(index + 1))) }
    await model.load()
    await model.loadMoreIfNeeded(current: model.items[page - 1])
    await seed(MemoFactory.memo("new", age: 0))
    await model.load(quiet: true)
    #expect(ids.count == page + 5 && Set(ids).count == ids.count)
    #expect(ids.first == "new" && ids.last == "m\(page + 3)")

    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listMemos)
    await model.load(quiet: true)
    #expect(model.toast == nil && model.link == .unreachable)
    #expect(ids.count == page + 5)
  }

  @Test("a conversation on an older page that lost its last turn elsewhere does not outlive the reload")
  func changeBeyondTheFirstPage() async throws {
    let page = HistoryFilters.pageSize
    for index in 0..<page { await seed(MemoFactory.memo("m\(index)", age: Double(index + 1))) }
    await seed(
      MemoFactory.memo("a", age: Double(page + 20), threadId: "a"),
      MemoFactory.memo("b", age: Double(page + 10), threadId: "a"))
    await model.load()
    await model.loadMoreIfNeeded(current: model.items[page - 1])
    #expect(ids.last == "b")

    _ = try await client.deleteMemo(id: "b")
    await model.handle(event("b"))
    #expect(!ids.contains("b") && ids.count == page)
  }

  @Test("only the last row triggers the next page")
  func pagingTriggersOnTheLastRow() async {
    let page = HistoryFilters.pageSize
    for index in 0..<page + 1 { await seed(MemoFactory.memo("m\(index)", age: Double(index))) }
    await model.load()
    await model.loadMoreIfNeeded(current: model.items[0])
    #expect(model.items.count == page)
    await model.loadMoreIfNeeded(current: model.items[page - 1])
    #expect(model.items.count == page + 1)
  }

  @Test("a filter reaches the server and a failed load flags the error")
  func filtersAndFailure() async {
    await seed(MemoFactory.memo("plain", age: 5), MemoFactory.memo("star", age: 10, favorite: true))
    model.filters.toggle(.favorites)
    await model.load()
    #expect(ids == ["star"])
    #expect(await client.calls.last == .listMemos(ListMemosQuery(limit: 50, favorite: true, collapse: true)))

    await client.enqueueFailure(.unexpectedStatus(500), for: .listMemos)
    await model.load()
    #expect(model.loadFailed)
    await model.load()
    #expect(!model.loadFailed)
  }

  @Test("a failed load after a filter change shows the error, not the previous filter's rows")
  func failedLoadClearsStaleRows() async {
    for index in 0..<HistoryFilters.pageSize + 1 { await seed(MemoFactory.memo("m\(index)", age: Double(index))) }
    await model.load()
    let last = model.items[model.items.count - 1]
    model.filters.toggle(.favorites)
    await client.enqueueFailure(.unexpectedStatus(500), for: .listMemos)
    await model.load()
    #expect(model.memos.isEmpty)
    #expect(model.loadFailed)

    let listCalls = await client.calls.filter { if case .listMemos = $0 { true } else { false } }.count
    await model.loadMoreIfNeeded(current: last)
    #expect(await client.calls.filter { if case .listMemos = $0 { true } else { false } }.count == listCalls)
  }

  @Test("the cursor of one filter set never pages another")
  func cursorBelongsToItsFilters() async {
    for index in 0..<HistoryFilters.pageSize + 1 { await seed(MemoFactory.memo("m\(index)", age: Double(index))) }
    await model.load()
    let last = model.items[model.items.count - 1]
    model.filters.toggle(.favorites)
    await model.loadMoreIfNeeded(current: last)
    #expect(model.items.count == HistoryFilters.pageSize)
    #expect(await client.calls.last == .listMemos(ListMemosQuery(limit: 50, collapse: true)))
  }

  @Test("a failed refresh with the same filters keeps the rows and says so")
  func failedRefreshKeepsRows() async {
    await seed(MemoFactory.memo("a"))
    await model.load()
    await client.enqueueFailure(.unexpectedStatus(500), for: .listMemos)
    await model.load()
    #expect(ids == ["a"])
    #expect(model.toast?.kind == .error)
  }

  @Test("a page that fails says so, and Retry loads it")
  func failedPageRetries() async {
    let page = HistoryFilters.pageSize
    for index in 0..<page + 1 { await seed(MemoFactory.memo("m\(index)", age: Double(index))) }
    await model.load()
    await client.enqueueFailure(.unexpectedStatus(500), for: .listMemos)
    await model.loadMoreIfNeeded(current: model.items[page - 1])
    #expect(model.pageFailed && model.items.count == page)
    #expect(model.listState == .ready)

    // A reload that keeps the older pages has not read the failed one.
    await model.load()
    #expect(model.pageFailed)

    await model.loadMore()
    #expect(!model.pageFailed && model.items.count == page + 1)
  }

  @Test("a pull to refresh and a filter change clear a failed page")
  func reloadClearsFailedPage() async {
    for index in 0..<HistoryFilters.pageSize + 1 { await seed(MemoFactory.memo("m\(index)", age: Double(index))) }
    for reload in [true, false] {
      await model.load(fromTop: true)
      await client.enqueueFailure(.unexpectedStatus(500), for: .listMemos)
      await model.loadMore()
      #expect(model.pageFailed)
      if !reload { model.filters.toggle(.favorites) }
      await model.load(fromTop: reload)
      #expect(!model.pageFailed)
    }
  }

  @Test("the list is loading until the first page, then failed or ready")
  func listStates() async {
    #expect(model.listState == .loading)
    await client.enqueueFailure(.unexpectedStatus(500), for: .listMemos)
    await model.load()
    #expect(model.listState == .failed && model.offlineSince == nil)
    await model.load()
    #expect(model.listState == .ready)
  }

  // MARK: Flag actions

  @Test("done dims a memo in place and tells the server")
  func doneDims() async throws {
    await seed(MemoFactory.memo("new", age: 10), MemoFactory.memo("older", age: 600))
    await model.load()
    await model.toggleDone(try #require(model.memos.last))
    #expect(ids == ["new", "older"])
    #expect(model.memos[1].done)
    #expect(try await serverFlags("older").done)
    #expect(await client.calls.contains(.setFlags(id: "older", done: true, favorite: nil, archived: nil)))
  }

  @Test("a second done swipe undoes it")
  func doneToggles() async throws {
    await seed(MemoFactory.memo("a", done: true))
    await model.load()
    await model.toggleDone(model.memos[0])
    #expect(!model.memos[0].done)
    #expect(try await !serverFlags("a").done)
  }

  @Test("favorite keeps the row and marks it")
  func favoriteMarks() async throws {
    await seed(MemoFactory.memo("a"))
    await model.load()
    await model.toggleFavorite(model.memos[0])
    #expect(model.memos[0].favorite)
    #expect(try await serverFlags("a").favorite)
  }

  @Test("unfavoriting under the Favorites filter removes the row")
  func unfavoriteLeavesFavorites() async {
    await seed(MemoFactory.memo("a", age: 1, favorite: true), MemoFactory.memo("b", age: 2, favorite: true))
    model.filters.toggle(.favorites)
    await model.load()
    await model.toggleFavorite(model.memos[0])
    #expect(ids == ["b"])
  }

  @Test("archive removes the row; under the Archived filter the unarchive does")
  func archiveRemoves() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    await model.toggleArchived(model.memos[0])
    #expect(ids == ["b"])
    #expect(try await serverFlags("a").archived)

    model.filters.toggle(.archived)
    await model.load()
    #expect(ids == ["a"])
    await model.toggleArchived(model.memos[0])
    #expect(ids.isEmpty)
    #expect(try await !serverFlags("a").archived)
  }

  @Test("a refused flag change rolls the row back and says so")
  func flagRollback() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    await client.enqueueFailure(.unexpectedStatus(500), for: .setFlags)
    await model.toggleArchived(model.memos[0])
    #expect(ids == ["a", "b"])
    #expect(!model.memos[0].archived)
    #expect(model.toast?.kind == .error)

    await client.enqueueFailure(.unexpectedStatus(500), for: .setFlags)
    await model.toggleDone(model.memos[0])
    #expect(!model.memos[0].done)
  }

  @Test("a flag change whose answer arrives after a delete does not bring the memo back")
  func staleFlagsAfterDelete() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    let flagged = model.memos[0]
    let gate = await client.hold(.setFlags)
    let flags = Task { await model.toggleFavorite(flagged) }
    await gate.waitUntilHeld()
    await model.delete(flagged)
    gate.release()
    await flags.value
    #expect(ids == ["b"])
  }

  @Test("a failed flag change whose answer arrives after a delete does not roll the row back")
  func staleRollbackAfterDelete() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    await client.enqueueFailure(.unexpectedStatus(500), for: .setFlags)
    let flagged = model.memos[0]
    let gate = await client.hold(.setFlags)
    let flags = Task { await model.toggleDone(flagged) }
    await gate.waitUntilHeld()
    await model.delete(flagged)
    gate.release()
    await flags.value
    #expect(ids == ["b"])
  }

  @Test("an undo whose answer arrives after a second delete does not show the memo")
  func staleUndoAfterDelete() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    await model.delete(model.memos[0])
    let gate = await client.hold(.restoreMemo)
    let undo = Task { await model.undoDelete() }
    await gate.waitUntilHeld()
    // The restore has run on the server; a refresh shows the memo again and the user deletes it a second time
    // before the first restore's answer lands.
    await model.load()
    #expect(ids == ["a", "b"])
    await model.delete(model.memos[0])
    gate.release()
    await undo.value
    #expect(ids == ["b"])
  }

  @Test("a memo created on this device shows at the top at once and is not doubled by the next refresh")
  func insertCreated() async {
    await seed(MemoFactory.memo("a", age: 100))
    await model.load()
    let created = MemoFactory.memo("typed", age: 1, typed: true)
    model.insert(created)
    #expect(ids == ["typed", "a"])

    await seed(created)
    await model.load()
    #expect(ids == ["typed", "a"])
  }

  // MARK: Delete and undo

  @Test("delete removes the row at once and offers the undo, which restores it in place")
  func deleteAndUndo() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2), MemoFactory.memo("c", age: 3))
    await model.load()
    await model.delete(model.memos[1])
    #expect(ids == ["a", "c"])
    #expect(model.toast?.kind == .undoDelete(memoID: "b"))
    #expect(try await serverFlags("b").isDeleted)

    await model.undoDelete()
    #expect(ids == ["a", "b", "c"])
    #expect(model.toast == nil)
    #expect(try await !serverFlags("b").isDeleted)
    #expect(await client.calls.contains(.restoreMemo(id: "b")))
  }

  @Test("a refused delete puts the row back")
  func deleteRollback() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    await client.enqueueFailure(.unexpectedStatus(500), for: .deleteMemo)
    await model.delete(model.memos[0])
    #expect(ids == ["a", "b"])
    #expect(model.toast?.kind == .error)
  }

  @Test("a memo the pipeline is still driving is not deletable")
  func deleteNeedsSettled() async {
    await seed(MemoFactory.memo("busy", state: .transcribed))
    await model.load()
    await model.delete(model.memos[0])
    #expect(ids == ["busy"])
    #expect(await !client.calls.contains(.deleteMemo(id: "busy")))
  }

  @Test("dismissing a stale toast leaves the newer one")
  func dismissIsKeyed() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    await model.delete(model.memos[0])
    let first = model.toast
    await model.delete(model.memos[0])
    model.dismissToast(id: try #require(first).id)
    #expect(model.toast != nil)
    model.dismissToast(id: try #require(model.toast).id)
    #expect(model.toast == nil)
  }

  // MARK: Live updates

  private func event(_ id: String, _ state: MemoState = .notified) -> ServerEvent {
    .memoUpdated(MemoEvent(id: id, state: state, at: MemoFactory.now))
  }

  @Test("each update bumps that memo's revision, which is what reloads an open detail")
  func eventBumpsRevision() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    #expect(model.revision(of: "a") == 0)
    await model.handle(event("a"))
    await model.handle(event("a"))
    #expect(model.revision(of: "a") == 2)
    #expect(model.revision(of: "b") == 0)
  }

  @Test("an update for a memo in the list refreshes the row in place")
  func eventUpdatesRow() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    _ = try await client.setFlags(id: "b", done: nil, favorite: true, archived: nil)
    await model.handle(event("b"))
    #expect(ids == ["a", "b"])
    #expect(model.memos[1].favorite)
  }

  @Test("an update for a new memo inserts it where it sorts")
  func eventInserts() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("c", age: 3))
    await model.load()
    await seed(MemoFactory.memo("b", age: 2), MemoFactory.memo("fresh", age: 0))
    await model.handle(event("b"))
    await model.handle(event("fresh"))
    #expect(ids == ["fresh", "a", "b", "c"])
  }

  @Test("a memo that no longer matches the active filter leaves the list")
  func eventLeavesFilter() async throws {
    await seed(MemoFactory.memo("a", age: 1, favorite: true), MemoFactory.memo("b", age: 2, favorite: true))
    model.filters.toggle(.favorites)
    await model.load()
    _ = try await client.setFlags(id: "a", done: nil, favorite: false, archived: nil)
    await model.handle(event("a"))
    #expect(ids == ["b"])

    await seed(MemoFactory.memo("x", age: 0))
    await model.handle(event("x"))
    #expect(ids == ["b"])
  }

  @Test("a delete from another device removes the row")
  func eventRemovesDeleted() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    await model.load()
    _ = try await client.deleteMemo(id: "a")
    await model.handle(event("a"))
    #expect(ids == ["b"])
  }

  // MARK: Hidden memos and the media cache

  private final class Evictions {
    var ids: [String] = []
  }

  @Test("a hidden memo stays hidden after a relaunch until its delete settles")
  func hiddenSurvivesRelaunch() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    let store = InMemoryHiddenMemoStore()
    let first = HistoryModel(client: client, hiddenStore: store)
    await first.load()
    first.hide("a")
    #expect(first.memos.map(\.id) == ["b"])
    #expect(store.load() == ["a"])

    // The relaunch: a new model over the same store never shows the memo, whatever the server still lists.
    let relaunched = HistoryModel(client: client, hiddenStore: store)
    await relaunched.load()
    #expect(relaunched.memos.map(\.id) == ["b"])

    relaunched.unhide("a")
    #expect(store.load().isEmpty)
    await relaunched.load()
    #expect(relaunched.memos.map(\.id) == ["a", "b"])
  }

  @Test("a create hand-off that arrives after the discard's delete settled does not bring the memo back")
  func lateInsertAfterUnhide() async {
    await seed(MemoFactory.memo("a", age: 100))
    await model.load()
    let discarded = MemoFactory.memo("gone", age: 1, typed: true)
    model.hide("gone")
    model.unhide("gone")
    model.insert(discarded)  // the unordered hand-off, now behind both changes
    #expect(ids == ["a"])

    model.insert(MemoFactory.memo("other", age: 2, typed: true))
    #expect(ids == ["other", "a"])
  }

  @Test("a deleted memo comes back after Undo, also one this session hid and unhid before")
  func undoBringsTheRowBack() async {
    await seed(MemoFactory.memo("a", age: 100), MemoFactory.memo("b", age: 50))
    await model.load()
    await model.delete(model.memos[0])
    #expect(ids == ["a"])
    await model.undoDelete()
    #expect(ids == ["b", "a"])

    model.hide("b")
    model.unhide("b")
    model.insert(MemoFactory.memo("b", age: 50))  // the late create hand-off is ignored
    #expect(ids == ["a"])
    await model.load()
    await model.delete(model.memos[0])
    await model.undoDelete()
    #expect(ids == ["b", "a"])
  }

  @Test("settling a delete that was never hidden changes nothing")
  func unhideUnknown() {
    let store = InMemoryHiddenMemoStore(["x"])
    let model = HistoryModel(client: client, hiddenStore: store)
    model.unhide("other")
    #expect(store.load() == ["x"])
  }

  @Test("at launch only the restored ids with a queued delete stay hidden")
  func reconcileHidden() async {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2))
    let store = InMemoryHiddenMemoStore(["a", "b"])
    let model = HistoryModel(client: client, hiddenStore: store)
    model.reconcileHidden(pendingDeletions: ["a"])
    #expect(store.load() == ["a"])
    await model.load()
    #expect(model.memos.map(\.id) == ["b"])
  }

  @Test("a memo hidden this session is never dropped by the launch reconcile, even when it has no delete listed yet")
  func reconcileKeepsWhatWasHiddenSinceLaunch() async {
    let store = InMemoryHiddenMemoStore(["old"])
    let model = HistoryModel(client: client, hiddenStore: store)
    model.hide("new")  // discarded while the outbox was still being read
    model.reconcileHidden(pendingDeletions: [])
    #expect(store.load() == ["new"])

    // Hidden again in this session, a restored id is this session's too.
    let againStore = InMemoryHiddenMemoStore(["x"])
    let again = HistoryModel(client: client, hiddenStore: againStore)
    again.hide("x")
    again.reconcileHidden(pendingDeletions: [])
    #expect(againStore.load() == ["x"])
  }

  @Test("the user defaults store round-trips the ids and removes its key when empty")
  func userDefaultsStore() throws {
    let suite = "iris-hidden-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = UserDefaultsHiddenMemoStore(suiteName: suite)
    #expect(store.load().isEmpty)
    store.save(["b", "a"])
    #expect(UserDefaultsHiddenMemoStore(suiteName: suite).load() == ["a", "b"])
    store.save([])
    #expect(defaults.object(forKey: UserDefaultsHiddenMemoStore.key) == nil)
  }

  @Test("a deleted or hidden memo, and one deleted on another device, drops its cached media")
  func evictsMedia() async throws {
    await seed(MemoFactory.memo("a", age: 1), MemoFactory.memo("b", age: 2), MemoFactory.memo("c", age: 3))
    let evictions = Evictions()
    let model = HistoryModel(client: client, evictMedia: { evictions.ids.append($0) })
    await model.load()

    await model.delete(model.memos[0])
    #expect(evictions.ids == ["a"])

    model.hide("b")
    #expect(evictions.ids == ["a", "b"])

    // Deleted on another device: the event brings the soft-deleted memo.
    _ = try await client.deleteMemo(id: "c")
    await model.handle(event("c"))
    #expect(evictions.ids == ["a", "b", "c"])
    #expect(model.memos.isEmpty)
  }

  @Test("under a search the server decides whether a new memo belongs")
  func eventUnderSearchReloads() async {
    await seed(MemoFactory.memo("a", age: 1))
    model.filters.searchText = "memo b"
    await model.load()
    #expect(ids.isEmpty)
    await seed(MemoFactory.memo("b", age: 2))
    await model.handle(event("b"))
    #expect(ids == ["b"])
  }

  @Test("the event stream drives the list until cancelled")
  func streamDrivesList() async throws {
    await seed(MemoFactory.memo("a", age: 1))
    await model.load()
    let follow = Task { await model.observeEvents() }
    await seed(MemoFactory.memo("b", age: 0))
    client.emit(event("b"))
    for _ in 0..<200 where ids != ["b", "a"] { try await Task.sleep(for: .milliseconds(10)) }
    follow.cancel()
    #expect(ids == ["b", "a"])
  }

  // MARK: Server link

  @Test("the link follows the list loads: live after an answer, unreachable without one, rejected on a 401")
  func linkFollowsLoads() async {
    #expect(model.link == .unknown)
    await model.load()
    #expect(model.link == .live)

    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listMemos)
    await model.load()
    #expect(model.link == .unreachable)

    await client.enqueueFailure(.unauthorized, for: .listMemos)
    await model.load()
    #expect(model.link == .rejected)

    await client.enqueueFailure(
      .server(status: 500, body: ErrorBody(error: .unavailable, message: "down")), for: .listMemos)
    await model.load()
    // A server that answers with its own error is there: the link is not reset to unreachable.
    #expect(model.link == .rejected)

    await model.load()
    #expect(model.link == .live)
  }

  @Test("a gateway 5xx without a contract body reads as unreachable, not as a live link")
  func gatewayFailure() async {
    await model.load()
    for status in [502, 503, 504] {
      await client.enqueueFailure(.unexpectedStatus(status), for: .listMemos)
      await model.load()
      #expect(model.link == .unreachable)
      await model.load()
      #expect(model.link == .live)
    }
    await client.enqueueFailure(.unexpectedStatus(418), for: .listMemos)
    await model.load()
    #expect(model.link == .live)
  }

  @Test("a dropped event stream marks the server unreachable, the next event live again")
  func linkFollowsTheStream() async throws {
    let follow = Task { await model.observeEvents() }
    client.emit(.ready)
    for _ in 0..<200 where model.link != .live { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.link == .live)

    client.finishEvents(throwing: APIError.transport(.networkConnectionLost))
    for _ in 0..<200 where model.link != .unreachable { try await Task.sleep(for: .milliseconds(10)) }
    follow.cancel()
    #expect(model.link == .unreachable)
  }

  @Test("a load that was superseded and then fails does not mark the server unreachable")
  func supersededLoadFailure() async {
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listMemos)
    let gate = await client.hold(.listMemos)
    let older = Task { await model.load() }
    await gate.waitUntilHeld()
    await model.load()
    #expect(model.link == .live)

    gate.release()
    await older.value
    #expect(model.link == .live)
  }

  @Test("only a missing answer marks the server unreachable: a body that does not decode leaves the link")
  func decodingFailureIsAnAnswer() async {
    await model.load()
    await client.enqueueFailure(.decoding("bad body"), for: .listMemos)
    await model.load()
    #expect(model.link == .live)
  }

  @Test("cancelling the follow, or a clean close of the stream, does not mark the server down")
  func cancelledFollowKeepsTheLink() async throws {
    let follow = Task { await model.observeEvents() }
    client.emit(.ready)
    for _ in 0..<200 where model.link != .live { try await Task.sleep(for: .milliseconds(10)) }
    follow.cancel()
    await follow.value
    #expect(model.link == .live)

    let second = HistoryModel(client: client)
    let closed = Task { await second.observeEvents() }
    client.finishEvents()
    for _ in 0..<50 { try await Task.sleep(for: .milliseconds(10)) }
    closed.cancel()
    #expect(second.link != .unreachable)
  }
}

@MainActor
@Suite("HistoryModel copy")
struct HistoryModelCopyTests {
  let pasteboard = FakePasteboard()
  let model: HistoryModel

  init() {
    model = HistoryModel(client: FakeAPIClient(now: { MemoFactory.now }), pasteboard: pasteboard)
  }

  @Test("Copy on a row puts the trimmed transcript on the pasteboard and confirms with an info toast")
  func copiesTheTranscript() {
    model.copyTranscript(of: MemoFactory.memo("a", transcript: "  Plane den Wochenplan. \n"))
    #expect(pasteboard.copied == ["Plane den Wochenplan."])
    #expect(model.toast?.kind == .info)
  }

  @Test("Copy on a continued transcript's row puts every part on the pasteboard, in order")
  func copiesTheWholeTranscript() async throws {
    let client = FakeAPIClient(now: { MemoFactory.now })
    let model = HistoryModel(client: client, pasteboard: pasteboard)
    let first = MemoFactory.memo("a", age: 20, mode: .transcribe, transcript: "One.")
    await client.seed(MemoFactory.detail(first))
    _ = try await client.createTextMemo(
      CreateTextMemoRequest(id: "b", mode: .transcribe, startedAt: MemoFactory.now, text: "Two.", threadId: "a"))

    await model.copyTranscript(of: try await client.memo(id: "a").memo)?.value
    #expect(pasteboard.copied == ["One.\n\nTwo."])
    #expect(model.toast?.kind == .info)
  }

  @Test("Copy on a first part whose row predates the continuation still copies every part")
  func copiesAContinuedTranscriptFromAStaleRow() async throws {
    let client = FakeAPIClient(now: { MemoFactory.now })
    let model = HistoryModel(client: client, pasteboard: pasteboard)
    await client.seed(MemoFactory.detail(MemoFactory.memo("a", age: 20, mode: .transcribe, transcript: "One.")))
    let stale = try await client.memo(id: "a").memo
    let part = try await client.createTextMemo(
      CreateTextMemoRequest(id: "b", mode: .transcribe, startedAt: MemoFactory.now, text: "Two.", threadId: "a"))
    model.insert(part)
    #expect(stale.threadId == nil)

    await model.copyTranscript(of: stale)?.value
    #expect(pasteboard.copied == ["One.\n\nTwo."])
  }

  @Test("a memo without a transcript copies nothing and raises no toast")
  func nothingToCopy() {
    model.copyTranscript(of: MemoFactory.memo("b", transcript: "   "))
    #expect(pasteboard.copied.isEmpty)
    #expect(model.toast == nil)
  }
}
