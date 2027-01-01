import Foundation
import IrisCapture
import IrisCore
import Synchronization
import Testing

@testable import IrisMac

/// Polls until `condition` holds, but never forever: a missing event fails the test after `seconds` instead of hanging the run.
@MainActor
func eventually(seconds: Double = 10, _ condition: () async -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + .seconds(seconds)
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return await condition()
}

private final class RecordingPasteboard: Pasteboard {
  private(set) var copied: String?
  func copy(_ text: String) { copied = text }
}

@MainActor
@Suite("Mac composition root")
struct MacCompositionRootTests {
  /// The sample Hermes memo that finished with a summary.
  private static let finished = "0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34"

  private func fakeRoot(
    credentials: InMemoryCredentialStore = InMemoryCredentialStore(), poster: RecordingNotificationPoster? = nil,
    extra: [String] = []
  ) -> MacCompositionRoot {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument] + extra, credentials: credentials,
      poster: poster ?? RecordingNotificationPoster())
  }

  @Test("the fake composition loads the sample memos from launch, with no Keychain")
  func loadsHistory() async {
    let root = fakeRoot()
    #expect(root.mode == .fake && root.isConfigured && !root.needsOnboarding)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    #expect(root.history.memos.contains { $0.id == Self.finished })
  }

  @Test("a server that is not reached: saved rows with the offline date, else the error")
  func listStatesWhileDown() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "iris-mac-down-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let credentials = InMemoryCredentialStore()
    // Rows are saved per server: without a saved connection there is no server to keep them for.
    try credentials.save(#require(ConnectionCredentials(urlText: "https://iris.example.com", token: "token")))
    let server = try credentials.read()?.serverKey
    let makeRoot = { (store: HistorySnapshotStore) in
      MacCompositionRoot(
        arguments: [MacCompositionRoot.fakeDataArgument], credentials: credentials,
        poster: RecordingNotificationPoster(), historySnapshots: store)
    }
    let store = { HistorySnapshotStore(folder: folder, server: server, delay: .milliseconds(10)) }

    let bare = makeRoot(store())
    await bare.fakeAPI?.setListDown(true)
    bare.begin()
    #expect(await eventually { bare.history.listState == .failed })
    await bare.fakeAPI?.setListDown(false)

    let first = makeRoot(store())
    first.begin()
    #expect(await eventually { first.history.hasLoaded && !first.history.memos.isEmpty })
    #expect(
      await eventually { FileManager.default.fileExists(atPath: folder.appending(path: "history-all.json").path()) })

    let second = makeRoot(store())
    await second.fakeAPI?.setListDown(true)
    second.begin()
    #expect(await eventually { second.history.offlineSince != nil })
    #expect(!second.history.memos.isEmpty)
  }

  @Test("a refresh reads the lists again and keeps the selection and a draft")
  func refreshKeepsSelectionAndDraft() async {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    root.windowDidAppear()
    root.selectedMemoID = Self.finished
    let draft = root.composer(for: nil)
    draft.text = "half a sentence"
    let before = root.history.loadsFinished

    await root.refresh()

    #expect(root.history.loadsFinished > before && !root.windowHistory.memos.isEmpty && !root.isRefreshing)
    #expect(root.selectedMemoID == Self.finished)
    #expect(root.composer(for: nil).text == "half a sentence")
  }

  @Test("the freshness line: nothing while live, the age while polled, Offline when unreachable")
  func freshness() {
    let now = Date(timeIntervalSince1970: 1_000)
    let old = now.addingTimeInterval(-12)
    func label(down: TimeInterval?, _ link: ServerLink) -> String? {
      MacFreshness(downSince: down.map { now.addingTimeInterval(-$0) }, link: link, freshAsOf: old, now: now).label
    }
    #expect(label(down: nil, .live) == nil)
    #expect(label(down: 5, .live) == "Updated 12 s ago")
    #expect(label(down: 1, .unknown) == nil)
    #expect(label(down: 0, .unreachable) == "Offline")
    #expect(label(down: 5, .rejected) == nil)
  }

  @Test("a row's Copy puts every part of a continued transcript on the pasteboard, not the first part's words alone")
  func rowCopyIsTheWholeTranscript() async {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    // The list holds the transcript as one row, its newest part, under the first part's id.
    guard let first = root.history.memos.first(where: { $0.rowID == SampleData.transcriptThreadID }) else {
      Issue.record("the sample transcript is not in the list")
      return
    }
    let text = await root.wholeTranscript(of: first)
    #expect(text?.contains(SampleData.transcriptFirstText) == true)
    #expect(text?.contains(SampleData.transcriptSecondText) == true)
  }

  @Test("a row's Copy still fills the pasteboard when the row's own task is cancelled before the fetch ends")
  func rowCopyOutlivesTheRow() async throws {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    let row = try #require(root.history.memos.first { $0.rowID == SampleData.transcriptThreadID })
    let pasteboard = RecordingPasteboard()
    // The pointer leaves: the row's task is cancelled while the thread is still being read.
    let rowTask = Task { await root.copyTranscript(of: row, to: pasteboard) }
    rowTask.cancel()
    _ = await rowTask.value
    #expect(pasteboard.copied?.contains(SampleData.transcriptSecondText) == true)
  }

  @Test("a row's Copy of a continued transcript whose thread cannot be read copies nothing, not one part")
  func rowCopyNeedsTheThread() async throws {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    let row = try #require(root.history.memos.first { $0.rowID == SampleData.transcriptThreadID })
    await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .thread)
    #expect(await root.wholeTranscript(of: row) == nil)
  }

  @Test("a list copy with no thread yet still copies nothing when the fresh memo has one and the read fails")
  func rowCopyFollowsTheFreshMemo() async throws {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    var stale = try #require(root.history.memos.first { $0.rowID == SampleData.transcriptThreadID })
    stale.threadId = nil
    await root.fakeAPI?.enqueueFailure(.transport(.notConnectedToInternet), for: .thread)
    #expect(await root.wholeTranscript(of: stale) == nil)
  }

  @Test("a memo.done event on the live stream posts a notification, with the panel closed")
  func notifiesOnDone() async {
    let poster = RecordingNotificationPoster()
    let root = fakeRoot(poster: poster)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    // The sample memo is finished already (the list's baseline); a run through the pipeline is a new transition.
    try? await root.fakeAPI?.advance(Self.finished, to: .acted)
    try? await root.fakeAPI?.advance(Self.finished, to: .notified)
    #expect(await eventually { await !poster.posted.isEmpty })
    #expect(await poster.posted.first?.memoID == Self.finished)
  }

  @Test("a memo that finished while the stream was down is announced when the stream is back, once")
  func catchesUpAfterTheStreamReturns() async throws {
    let poster = RecordingNotificationPoster()
    let root = fakeRoot(poster: poster)
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    // The memo is still running when the connection is first read (the baseline) ...
    var detail = try await fake.memo(id: Self.finished)
    detail.memo.state = .acted
    await fake.seed(detail)
    fake.emit(.ready)
    #expect(await eventually { root.notifier.hasBaseline })
    #expect(await poster.posted.isEmpty)
    // ... and has finished by the time the stream says `ready` again, with no event in between.
    detail.memo.state = .notified
    await fake.seed(detail)
    fake.emit(.ready)
    #expect(await eventually { await poster.posted.map(\.memoID) == [Self.finished] })
    fake.emit(.ready)
    try? await Task.sleep(for: .milliseconds(300))
    #expect(await poster.posted.count == 1)
  }

  @Test("a create that waits out its backoff goes out when the stream says ready, not when its timer ends")
  func backedOffCreateGoesOutOnReady() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    await fake.enqueueFailure(.transport(.notConnectedToInternet), for: .createTextMemo)
    let typed = TextSubmission(
      id: MemoID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9)), mode: .hermes, text: "later", threadId: nil,
      startedAt: Date())
    #expect(await root.textOutbox.submitText(typed) == .queued)
    let backedOff = {
      await root.textOutbox.queuedItems().contains { if case .failed = $0.state { true } else { false } }
    }
    #expect(await backedOff())

    fake.emit(.ready)
    #expect(await eventually { !(await backedOff()) })
  }

  @Test("with the window closed, a ready after the first is one list request: the catch-up reads the list's page")
  func oneListRequestPerReady() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    fake.emit(.ready)
    #expect(await eventually { root.notifier.hasBaseline })
    try? await Task.sleep(for: .milliseconds(300))
    func lists() async -> Int {
      await fake.calls.filter { if case .listMemos = $0 { true } else { false } }.count
    }
    let before = await lists()
    let returns = root.reconnects
    fake.emit(.ready)
    #expect(await eventually { root.reconnects == returns + 1 })
    #expect(await eventually { await lists() > before })
    try? await Task.sleep(for: .milliseconds(400))
    #expect(await lists() == before + 1)
  }

  @Test("the catch-up reads the newest memos with no filter, whatever History is showing")
  func catchUpIsUnfiltered() async throws {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    root.history.filters.searchText = "no memo says this"
    let recent = try #require(await root.notifier.fetchRecent(MemoNotifier.catchUpPageSize))
    #expect(recent.contains { $0.id == Self.finished })
  }

  @Test("a popover click selects the memo for the main window and asks the app to open it")
  func opensWindow() {
    let root = fakeRoot()
    let before = root.windowRequest
    root.show("a")
    root.show("b")
    #expect(root.selectedMemoID == "b" && root.windowRequest == before + 2)
  }

  @Test("Open Iris opens the window as it is, without changing the selection")
  func opensWindowAsIs() {
    let root = fakeRoot()
    root.show("a")
    let before = root.windowRequest
    root.showMainWindow()
    #expect(root.selectedMemoID == "a" && root.windowRequest == before + 1)
  }

  @Test("the window's list is its own: a sidebar scope narrows it and leaves the popover's list unfiltered")
  func windowListIsSeparate() async {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    #expect(root.windowHistory !== root.history)
    #expect(root.scope == .chats && root.windowHistory.filters.scope == .chats, "the window starts on the chats")
    root.scope = .favorites
    #expect(root.windowHistory.filters.quick == .favorites)
    #expect(root.history.filters == HistoryFilters())
    root.windowHistory.filters.searchText = "journal"
    root.scope = .archive
    #expect(root.windowHistory.filters.query().archived && !root.windowHistory.filters.query().favorite)
    #expect(root.windowHistory.filters.searchText == "journal", "a scope change keeps the search")
    root.scope = nil
    #expect(root.scope == .archive, "a deselect keeps the scope")
    root.scope = .chats
    #expect(root.windowHistory.filters.quick == nil && !root.windowHistory.filters.query().archived)
  }

  @Test("the switch stays across Favorites and Archive, and choosing Chats turns it back to the chats")
  func switchAndEntries() {
    let root = fakeRoot()
    root.showTranscripts()
    #expect(root.scope == .chats && root.windowHistory.filters.scope == .transcripts)
    root.scope = .favorites
    #expect(root.windowHistory.filters.scope == .transcripts)
    root.scope = .chats
    #expect(root.windowHistory.filters.scope == .chats)
    #expect(root.history.filters == HistoryFilters(), "the popover's list is never narrowed")
    switchServer(root)
    #expect(root.windowHistory.filters.scope == .chats, "a new connection starts on the chats")
  }

  /// The window's list loads from its own view; a test loads it. `begin()` seeds the sample memos one at a time, so an early
  /// load finds only some of them: the root's own list loads after the seed, and the window's is read once that has.
  private func loadedWindow(_ root: MacCompositionRoot) async -> Bool {
    await eventually {
      guard !root.history.memos.isEmpty else { return false }
      await root.windowHistory.load()
      return !root.windowHistory.memos.isEmpty
    }
  }

  @Test("actions from the main window's list run, and are dropped after a connection change")
  func windowActionsRun() async {
    let root = fakeRoot()
    let fake = root.fakeAPI
    root.begin()
    #expect(await loadedWindow(root))
    let ran = Mutex(0)
    root.perform(on: root.windowHistory) { _ in ran.withLock { $0 += 1 } }
    #expect(await eventually { ran.withLock { $0 } == 1 })

    let stale = root.windowHistory
    let old = root.history
    switchServer(root)
    root.perform(on: stale) { _ in ran.withLock { $0 += 1 } }
    root.perform(on: old) { _ in ran.withLock { $0 += 1 } }
    try? await Task.sleep(for: .milliseconds(200))
    #expect(ran.withLock { $0 } == 1, "an action of the old connection never runs")
    _ = fake
  }

  @Test(
    "a memo opened from outside becomes held by the window list, and its actions then run: two toggles toggle twice")
  func openedMemoBecomesHeld() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    root.scope = .favorites
    root.windowHistory.filters.searchText = "nothing says this"
    root.toggleKindFilter("no-such-kind")
    root.toggleStateFilter(.failed)
    #expect(await eventually { !root.windowHistory.isLoading })
    await root.windowHistory.load()
    let memo = try await fake.memo(id: Self.finished).memo
    #expect(!root.windowHistory.memos.contains { $0.id == memo.id })

    await root.ensureHeld(memo)
    #expect(root.scope == .chats && root.windowHistory.filters.searchText.isEmpty)
    #expect(!root.windowHistory.filters.hasKindOrState, "a kind or state filter that hides the memo is cleared")
    #expect(root.windowHistory.memos.contains { $0.id == memo.id })

    let initial = memo.favorite
    let actions = MacMemoActions(root: root, model: root.windowHistory)
    actions.toggleFavorite(memo)
    actions.toggleFavorite(memo)
    #expect(
      await eventually { await fake.calls.filter { if case .setFlags = $0 { true } else { false } }.count == 2 })
    #expect(await eventually { await fake.memos[Self.finished]?.memo.favorite == initial })
  }

  @Test("Delete clears the selection at the tap, is off while queued, runs once, and frees the memo when done")
  func deleteIsQueuedOnce() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    let memo = try await fake.memo(id: Self.finished).memo
    let gate = await fake.hold(.deleteMemo)
    root.show(memo.id)
    let actions = MacMemoActions(root: root, model: root.windowHistory)

    actions.delete(memo)
    #expect(root.selectedMemoID == nil && root.deletingIDs == [memo.id], "cleared and marked at the tap")
    actions.delete(memo)
    await gate.waitUntilHeld()
    gate.release()
    #expect(await eventually { await fake.memos[Self.finished]?.memo.deletedAt != nil })
    #expect(await eventually { root.deletingIDs.isEmpty })
    #expect(await fake.calls.filter { if case .deleteMemo = $0 { true } else { false } }.count == 1)
  }

  @Test(
    "the detail toolbar's flags and Delete act on a conversation's row: every turn, and the open older turn leaves the pane"
  )
  func conversationRowActions() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    let start = Date()
    for (index, id) in ["conv-first", "conv-middle", "conv-second"].enumerated() {
      let at = start.addingTimeInterval(Double(index + 1) * 60)
      await fake.seed(
        MemoDetail(
          memo: Memo(
            id: id, mode: .hermes, device: "iphone", startedAt: at, state: .notified, transcript: id, threadId: "conv",
            createdAt: at, updatedAt: at),
          steps: []))
    }
    root.begin()
    #expect(await loadedWindow(root))
    let row = try #require(root.windowHistory.memos.first { $0.conversation != nil })
    #expect(row.id == "conv-second" && row.rowID == "conv-first" && row.conversation?.turns == 3)
    let opened = try await fake.memo(id: "conv-first").memo
    #expect(root.windowHistory.row(for: opened)?.id == row.id, "the pane's first turn finds the conversation's row")

    let actions = MacMemoActions(root: root, model: root.windowHistory)
    actions.toggleFavorite(opened)
    #expect(await eventually { await fake.memos["conv-first"]?.memo.favorite == true })
    #expect(await fake.memos["conv-second"]?.memo.favorite == true)

    // A banner opened a middle turn: neither the row's id nor the conversation's first memo.
    root.show("conv-middle")
    await root.detailModel(for: "conv-middle").load()
    #expect(root.selection(isPartOf: row), "the open turn belongs to the row's conversation")
    #expect(root.openRow(in: root.windowHistory)?.id == row.id, "the Delete key finds the row of an open older turn")
    actions.delete(row)
    #expect(root.selectedMemoID == nil, "the open turn leaves with its conversation")
    #expect(await eventually { await fake.memos["conv-first"]?.memo.deletedAt != nil })
    #expect(await fake.memos["conv-middle"]?.memo.deletedAt != nil)
    #expect(await fake.memos["conv-second"]?.memo.deletedAt != nil)
  }

  @Test("Delete on a memo that cannot be deleted keeps the selection")
  func undeletableKeepsSelection() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    var memo = try await fake.memo(id: Self.finished).memo
    memo.state = .received
    root.show(memo.id)
    MacMemoActions(root: root, model: root.windowHistory).delete(memo)
    #expect(root.selectedMemoID == memo.id && root.deletingIDs.isEmpty)
  }

  @Test("the Delete entry points ask first: nothing is deleted until the dialog's Delete, Cancel keeps the memo")
  func deleteAsksFirst() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    let memo = try await fake.memo(id: Self.finished).memo
    root.show(memo.id)
    let actions = MacMemoActions(root: root, model: root.windowHistory)

    actions.requestDelete(memo)
    let request = try #require(root.deleteRequest)
    #expect(request.memo.id == memo.id && request.inWindow)
    #expect(root.selectedMemoID == memo.id && root.deletingIDs.isEmpty, "asking changes nothing")

    actions.answer(request, .cancel)
    #expect(root.deleteRequest == nil && root.selectedMemoID == memo.id && root.deletingIDs.isEmpty)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await fake.memos[Self.finished]?.memo.deletedAt == nil)
    #expect(await fake.calls.filter { if case .deleteMemo = $0 { true } else { false } }.isEmpty)

    actions.requestDelete(memo)
    actions.answer(try #require(root.deleteRequest), .delete)
    #expect(await eventually { await fake.memos[Self.finished]?.memo.deletedAt != nil })
  }

  @Test("Archive instead archives the memo and deletes nothing; an archived memo is not archived again")
  func archiveInstead() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    let memo = try await fake.memo(id: Self.finished).memo
    #expect(!memo.archived)
    let actions = MacMemoActions(root: root, model: root.windowHistory)

    actions.requestDelete(memo)
    actions.answer(try #require(root.deleteRequest), .archive)
    #expect(root.deleteRequest == nil)
    #expect(await eventually { await fake.memos[Self.finished]?.memo.archived == true })
    #expect(await fake.memos[Self.finished]?.memo.deletedAt == nil)
    #expect(await fake.calls.filter { if case .deleteMemo = $0 { true } else { false } }.isEmpty)

    var archived = memo
    archived.archived = true
    actions.answer(MacDeleteRequest(memo: archived, inWindow: true), .archive)
    try await Task.sleep(for: .milliseconds(200))
    #expect(await fake.memos[Self.finished]?.memo.archived == true, "no second toggle un-archives it")
  }

  @Test("a Delete that cannot run asks nothing: a memo not deletable yet, and one whose delete is still queued")
  func deleteRequestGuards() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    var memo = try await fake.memo(id: Self.finished).memo
    let actions = MacMemoActions(root: root, model: root.windowHistory)
    memo.state = .received
    actions.requestDelete(memo)
    #expect(root.deleteRequest == nil)

    memo.state = .notified
    #expect(root.beginDelete(memo.id))
    actions.requestDelete(memo)
    #expect(root.deleteRequest == nil, "a delete already queued for the memo is not asked again")

    root.endDelete(memo.id)
    MacMemoActions(root: root, model: root.history).requestDelete(memo)
    #expect(root.deleteRequest?.inWindow == false, "the popover's list asks in the popover")
  }

  @Test("the detail model is one per memo until another is asked for or the connection changes")
  func modelsAreCached() throws {
    let root = fakeRoot()
    let first = root.detailModel(for: "a")
    #expect(root.detailModel(for: "a") === first && root.detailModel(for: "b") !== first)
    let before = root.detailModel(for: "a")
    switchServer(root)
    #expect(root.detailModel(for: "a") !== before)
  }

  @Test("the sidebar entries map onto the shared filters and leave the switch where it is")
  func scopesMapOntoFilters() {
    var filters = HistoryFilters()
    MacLibraryScope.chats.apply(to: &filters)
    #expect(filters.query() == HistoryFilters().query() && !filters.isFiltering)
    filters.scope = .transcripts
    MacLibraryScope.favorites.apply(to: &filters)
    #expect(filters.query().favorite && !filters.query().archived && !filters.query().thread)
    MacLibraryScope.archive.apply(to: &filters)
    #expect(filters.query().archived && !filters.query().favorite && filters.scope == .transcripts)
    MacLibraryScope.chats.apply(to: &filters)
    #expect(!filters.query().archived && !filters.isFiltering, "the next entry drops the previous narrowing")
  }

  @Test("the popover's Hermes and Transcribe buttons start a take in their own mode; the hotkey starts Hermes")
  func popoverPairStartsItsMode() async throws {
    let root = fakeRoot()
    let engine = try #require(root.fakeTake)
    root.recording.toggle(mode: .transcribe)
    await root.recording.settled()
    #expect(root.recording.isRecording && engine.startedModes == [.transcribe])
    root.recording.stop()
    await root.recording.settled()
    root.recording.toggle(mode: .hermes)
    await root.recording.settled()
    root.recording.stop()
    await root.recording.settled()
    root.recording.toggle()
    await root.recording.settled()
    #expect(engine.startedModes == [.transcribe, .hermes, .hermes])
    root.recording.cancel()
    await root.recording.settled()
  }

  @Test("the main window's Transcribe action starts a transcribe take and, while it runs, stops it")
  func toolbarTranscribeStartsAndStops() async throws {
    let root = fakeRoot()
    let engine = try #require(root.fakeTake)
    root.toggleTranscribe()
    await root.recording.settled()
    #expect(root.recording.isRecording && engine.startedModes == [.transcribe])
    root.toggleTranscribe()
    await root.recording.settled()
    #expect(
      !root.recording.isRecording && engine.startedModes == [.transcribe], "the second press stops, it starts nothing")
  }

  @Test("the sidebar filter puts the chosen kind and state on the list request, and Clear takes them off")
  func filterReachesTheListRequest() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    let kind = try #require(root.filterKinds.first)
    root.toggleKindFilter(kind)
    root.toggleStateFilter(.failed)
    await root.windowHistory.load()
    let queries = await fake.calls.compactMap { call -> ListMemosQuery? in
      if case .listMemos(let query) = call { query } else { nil }
    }
    let last = try #require(queries.last)
    #expect(last.kind == kind && last.state == .failed)
    #expect(root.filterKinds.contains(kind), "the chosen kind stays offered")
    root.scope = .favorites
    #expect(
      root.windowHistory.filters.query().kind == kind && root.windowHistory.filters.query().state == .failed
        && root.windowHistory.filters.query().favorite, "a scope change keeps the kind and the state")
    root.clearKindAndStateFilter()
    #expect(!root.windowHistory.filters.hasKindOrState && root.windowHistory.filters.query().favorite)
    #expect(root.history.filters == HistoryFilters(), "the popover's list is never filtered")
  }

  @Test(
    "opening a favorite transcript the switch hides turns the switch and stays on Favorites, with or without show",
    arguments: [true, false])
  func openedFavoriteStaysInFavorites(shown: Bool) async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await loadedWindow(root))
    _ = try await fake.setFlags(id: SampleData.transcriptThreadID, done: nil, favorite: true, archived: nil)
    root.scope = .favorites
    await root.windowHistory.load()
    let memo = try await fake.memo(id: SampleData.transcriptThreadID).memo
    if shown { root.show(memo.id) }
    await root.ensureHeld(memo)
    #expect(root.scope == .favorites && root.windowHistory.filters.scope == .transcripts)
    #expect(root.windowHistory.row(for: memo) != nil)
  }

  @Test("the window list loads its first page and finds the sample memos")
  func windowListLoads() async {
    let root = fakeRoot()
    root.begin()
    root.windowDidAppear()
    // The sample memos are seeded by `begin()`, so the first loads may be empty.
    #expect(
      await eventually {
        await root.windowHistory.load()
        return root.windowHistory.memos.contains { $0.id == Self.finished }
      })
    root.windowDidDisappear()
  }

  @Test("onboarding is for a real install with nothing saved; a saved connection and the fake composition skip it")
  func onboardingGate() throws {
    #expect(MacCompositionRoot(arguments: [], credentials: InMemoryCredentialStore()).needsOnboarding)
    #expect(
      !MacCompositionRoot(arguments: [], credentials: try savedConnection("https://iris.example.com", "t"))
        .needsOnboarding)
    #expect(!fakeRoot().needsOnboarding)
  }

  @Test("the onboarding, Settings and main window requests each count once")
  func windowRequests() {
    let root = fakeRoot()
    root.showOnboarding()
    root.showSettings()
    #expect(root.onboardingRequest == 1 && root.settingsRequest == 1 && root.windowRequest == 0)
  }

  @Test("saving from onboarding stores the connection, then the main window can open")
  func onboardingSaves() throws {
    let store = InMemoryCredentialStore()
    let root = MacCompositionRoot(arguments: [], credentials: store)
    #expect(root.needsOnboarding)
    root.connectionForm.urlText = "https://iris.example.com"
    root.connectionForm.tokenText = "token"
    root.connectionForm.save()
    #expect(try store.read()?.token == "token")
    #expect(!root.needsOnboarding)
    root.showMainWindow(source: "onboarding")
    #expect(root.windowRequest == 1)
  }

  @Test("production with nothing saved counts as not configured")
  func notConfigured() {
    let root = MacCompositionRoot(arguments: [], credentials: InMemoryCredentialStore())
    #expect(root.mode == .production && !root.isConfigured)
  }

  @Test("production with a saved connection is configured")
  func configured() throws {
    let store = InMemoryCredentialStore()
    try store.save(try #require(ConnectionCredentials(urlText: "https://iris.example.com", token: "t")))
    let root = MacCompositionRoot(arguments: [], credentials: store)
    #expect(root.isConfigured)
  }

  @Test("saving the connection stores it and bumps the revision")
  func saving() throws {
    let store = InMemoryCredentialStore()
    let root = fakeRoot(credentials: store)
    root.connectionForm.urlText = "https://iris.example.com"
    root.connectionForm.tokenText = "token"
    root.connectionForm.save()
    #expect(try store.read()?.token == "token")
    #expect(root.connectionRevision == 1)
    #expect(root.isConfigured)
    root.connectionForm.urlText = "http://iris.example.com"
    root.connectionForm.save()
    #expect(root.connectionForm.failure == .insecure && root.connectionRevision == 1)
  }

  @Test("an unanswered notification prompt holds neither History nor the event stream back; memos wait for the answer")
  func promptDoesNotBlockHistory() async {
    let poster = RecordingNotificationPoster(permission: .undetermined, holdsPrompt: true)
    let root = fakeRoot(poster: poster)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty && root.history.link == .live })
    #expect(await eventually { await poster.requests == 1 })
    root.fakeAPI?.emit(.memoUpdated(MemoEvent(id: Self.finished, state: .notified, at: .now)))
    root.fakeAPI?.emit(.memoDone(MemoEvent(id: Self.finished, state: .notified, at: .now)))
    #expect(await eventually { root.history.revision(of: Self.finished) > 0 })
    #expect(await poster.posted.isEmpty)
    await poster.answerPrompt(true)
    #expect(await eventually { await poster.posted.map(\.memoID) == [Self.finished] })
  }

  @Test("an open detail reloads when the stream says ready, not when a list request succeeds during an outage")
  func reconnectsCountStreamReady() async {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { root.history.link == .live })
    let before = root.reconnects
    await root.history.load()
    #expect(root.reconnects == before)
    root.fakeAPI?.emit(.ready)
    #expect(await eventually { root.reconnects > before })
  }

  @Test("a banner click opens the memo, unless the banner is of another connection")
  func clicksAreBoundToTheirConnection() {
    let root = fakeRoot()
    root.router.ready()
    let banner = root.notifier.connectionID
    root.openFromNotification(Self.finished, connection: banner)
    #expect(root.selectedMemoID == Self.finished)

    root.openFromNotification("other", connection: banner)
    switchServer(root)
    #expect(root.selectedMemoID == nil)
    root.openFromNotification(Self.finished, connection: banner)
    #expect(root.selectedMemoID == nil)
    root.openFromNotification(Self.finished, connection: root.notifier.connectionID)
    #expect(root.selectedMemoID == Self.finished)
  }

  private func savedConnection(_ url: String, _ token: String) throws -> InMemoryCredentialStore {
    let store = InMemoryCredentialStore()
    try store.save(try #require(ConnectionCredentials(urlText: url, token: token)))
    return store
  }

  @Test(
    "a banner from before a restart still opens its memo; the connection id changes only with the server URL or the token"
  )
  func connectionIDSurvivesRestart() throws {
    let before = MacCompositionRoot(arguments: [], credentials: try savedConnection("https://iris.example.com", "t1"))
    let banner = before.notifier.connectionID

    let restarted = MacCompositionRoot(
      arguments: [], credentials: try savedConnection("https://iris.example.com", "t1"))
    #expect(restarted.notifier.connectionID == banner)
    restarted.router.ready()
    restarted.openFromNotification(Self.finished, connection: banner)
    #expect(restarted.selectedMemoID == Self.finished)

    let otherToken = MacCompositionRoot(
      arguments: [], credentials: try savedConnection("https://iris.example.com", "t2"))
    let otherServer = MacCompositionRoot(
      arguments: [], credentials: try savedConnection("https://other.example.com", "t1"))
    #expect(otherToken.notifier.connectionID != banner && otherServer.notifier.connectionID != banner)
    otherServer.router.ready()
    otherServer.openFromNotification(Self.finished, connection: banner)
    #expect(otherServer.selectedMemoID == nil)
    #expect(!banner.contains("t1") && !banner.contains("iris"))
  }

  @Test("saving the same connection again keeps the banners valid; saving another one invalidates them")
  func savingKeepsOrRotatesTheID() throws {
    let root = fakeRoot()
    root.connectionForm.urlText = "https://iris.example.com"
    root.connectionForm.tokenText = "t1"
    root.connectionForm.save()
    let saved = root.notifier.connectionID
    root.connectionForm.save()
    #expect(root.notifier.connectionID == saved)
    root.connectionForm.tokenText = "t2"
    root.connectionForm.save()
    #expect(root.notifier.connectionID != saved)
  }

  @Test("the event stream runs while the first list request is still unanswered")
  func streamDoesNotWaitForTheList() async throws {
    let poster = RecordingNotificationPoster()
    let root = fakeRoot(poster: poster)
    let fake = try #require(root.fakeAPI)
    let gate = await fake.hold(.listMemos)
    root.begin()
    await gate.waitUntilHeld()
    #expect(root.history.memos.isEmpty)

    // `ready` reloads the list and starts the notifier's baseline catch-up, though the first list request is still out. The
    // baseline records what is finished already; a memo's finish is announced only as a transition after it, so wait for it
    // (the two race otherwise: a `memo.done` noted before the baseline fetch lands is announced, one after it is not).
    fake.emit(.ready)
    #expect(await eventually { !root.history.memos.isEmpty })
    #expect(await eventually { root.notifier.hasBaseline })
    try await fake.advance(Self.finished, to: .acted)
    try await fake.advance(Self.finished, to: .notified)
    #expect(await eventually { await poster.posted.map(\.memoID) == [Self.finished] })
    gate.release()
  }

  @Test("two taps on one memo reach the server in order, each on the memo as it is then: the last tap wins")
  func actionsOnOneMemoAreSerialized() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    let id = Self.finished
    let initial = try #require(root.history.memos.first { $0.id == id }).favorite
    let gate = await fake.hold(.setFlags)

    func tap() {
      root.perform(on: root.history, memoID: id) { model in
        guard let current = model.memos.first(where: { $0.id == id }) else { return }
        await model.toggleFavorite(current)
      }
    }
    tap()
    await gate.waitUntilHeld()
    tap()
    try? await Task.sleep(for: .milliseconds(150))
    let during = await fake.calls.filter { if case .setFlags = $0 { true } else { false } }.count
    #expect(during == 1, "the second tap went out while the first was still on the wire")

    gate.release()
    #expect(
      await eventually {
        await fake.calls.filter { if case .setFlags = $0 { true } else { false } }.count == 2
      })
    #expect(await eventually { await fake.memos[id]?.memo.favorite == initial })
  }

  @Test("a connection change replaces both lists, clears the selection and forgets what was announced")
  func switchingServers() async {
    let poster = RecordingNotificationPoster()
    let root = fakeRoot(poster: poster)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    let before = root.history
    let windowBefore = root.windowHistory
    root.show(Self.finished)

    root.connectionForm.urlText = "https://other.example.com"
    root.connectionForm.tokenText = "token"
    root.connectionForm.save()
    #expect(root.history !== before && root.windowHistory !== windowBefore)
    #expect(root.selectedMemoID == nil)
    #expect(await eventually { !root.history.memos.isEmpty })
  }

  private func switchServer(_ root: MacCompositionRoot) {
    root.connectionForm.urlText = "https://other.example.com"
    root.connectionForm.tokenText = "token"
    root.connectionForm.save()
  }

  @Test("a start whose server never answers shows the last rows in both lists; another server shows and keeps none")
  func savedLists() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "iris-mac-history-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let credentials = InMemoryCredentialStore()
    try credentials.save(#require(ConnectionCredentials(urlText: "https://iris.example.com", token: "token")))
    let server = try credentials.read()?.serverKey
    let makeRoot = {
      MacCompositionRoot(
        arguments: [MacCompositionRoot.fakeDataArgument], credentials: credentials,
        poster: RecordingNotificationPoster(),
        historySnapshots: HistorySnapshotStore(folder: folder, server: server, delay: .milliseconds(10)))
    }
    let files = { (try? FileManager.default.contentsOfDirectory(atPath: folder.path()).sorted()) ?? [] }

    let first = makeRoot()
    first.begin()
    #expect(await eventually { first.history.hasLoaded && !first.history.memos.isEmpty })
    await first.windowHistory.load()
    #expect(await eventually { files() == ["history-all.json", "history-chats.json"] })

    let second = makeRoot()
    let fake = try #require(second.fakeAPI)
    var gates: [FakeAPIClient.Gate] = []
    for _ in 0..<6 { gates.append(await fake.hold(.listMemos)) }
    defer { for gate in gates { gate.release() } }
    second.begin()
    let window = second.windowHistory
    let loading = Task { await window.load() }
    #expect(await eventually { second.history.memos.map(\.id) == first.history.memos.map(\.id) })
    #expect(await eventually { window.memos.map(\.id) == first.windowHistory.memos.map(\.id) })
    #expect(!second.history.hasLoaded && !window.hasLoaded && second.history.freshAsOf == nil)

    switchServer(second)
    #expect(await eventually { files().isEmpty })
    #expect(second.history.memos.isEmpty && second.windowHistory.memos.isEmpty)
    for gate in gates { gate.release() }
    await loading.value
  }

  @Test("a row action runs on the model it was made for, and is dropped when the connection changed first")
  func queuedActionsAreBoundToTheirConnection() async {
    let root = fakeRoot()
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    var ran: [String] = []
    root.perform(on: root.history) { _ in ran.append("current") }
    #expect(await eventually { ran == ["current"] })

    let old = root.history
    root.perform(on: old) { _ in ran.append("old") }
    switchServer(root)
    root.perform(on: old) { _ in ran.append("old again") }
    try? await Task.sleep(for: .milliseconds(200))
    #expect(ran == ["current"])
  }

  @Test("a memo.done on the stream announces the memo once, with no memo.updated and no History hook")
  func memoDoneOnTheStreamPosts() async throws {
    let poster = RecordingNotificationPoster()
    let root = fakeRoot(poster: poster)
    let fake = try #require(root.fakeAPI)
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    var detail = try await fake.memo(id: Self.finished)
    detail.memo.state = .acted
    await fake.seed(detail)
    fake.emit(.memoUpdated(MemoEvent(id: Self.finished, state: .acted, at: .now)))
    detail.memo.state = .notified
    await fake.seed(detail)
    let done = MemoEvent(id: Self.finished, state: .notified, at: .now)
    fake.emit(.memoDone(done))
    #expect(await eventually { await poster.posted.map(\.memoID) == [Self.finished] })
    fake.emit(.memoDone(done))
    try? await Task.sleep(for: .milliseconds(300))
    #expect(await poster.posted.count == 1)
  }
}

@Suite("Mac connection status")
struct MacConnectionStatusTests {
  @Test("the line follows the app's own traffic, and never says Connected for a server it cannot reach")
  func tones() {
    #expect(MacConnectionStatus(isConfigured: false, link: .live).tone == .warn)
    #expect(MacConnectionStatus(isConfigured: true, link: .live) == .init(isConfigured: true, link: .live))
    #expect(MacConnectionStatus(isConfigured: true, link: .live).tone == .good)
    #expect(MacConnectionStatus(isConfigured: true, link: .unreachable).tone == .bad)
    #expect(MacConnectionStatus(isConfigured: true, link: .unreachable).hint != nil)
    #expect(MacConnectionStatus(isConfigured: true, link: .rejected).tone == .bad)
    #expect(MacConnectionStatus(isConfigured: true, link: .unknown).tone == .muted)
  }

  @Test("the line shows only while the link is not connected")
  func shownOnlyWhenNotConnected() {
    #expect(!MacConnectionStatus(isConfigured: true, link: .live).isShown)
    #expect(MacConnectionStatus(isConfigured: true, link: .unknown).isShown)
    #expect(MacConnectionStatus(isConfigured: true, link: .unreachable).isShown)
    #expect(MacConnectionStatus(isConfigured: true, link: .rejected).isShown)
    #expect(MacConnectionStatus(isConfigured: false, link: .live).isShown)
    #expect(MacConnectionStatus(isConfigured: false, link: .unknown).isShown)
  }
}

@Suite("Mac sidebar Favorites count")
struct MacFavoritesCountTests {
  private func memo(_ id: Int, favorite: Bool) -> Memo {
    Memo(
      id: "00000000-0000-4000-8000-\(String(format: "%012d", id))", mode: .hermes, device: "mac", startedAt: .now,
      state: .received, favorite: favorite, createdAt: .now, updatedAt: .now)
  }

  @Test("no count without a favorite; the count of favorites otherwise; a longer list than loaded adds a plus")
  func text() {
    let none = [memo(1, favorite: false), memo(2, favorite: false)]
    #expect(MacFavoritesCount.text(memos: [], hasMore: false) == nil)
    #expect(MacFavoritesCount.text(memos: none, hasMore: true) == nil)
    let some = none + [memo(3, favorite: true), memo(4, favorite: true)]
    #expect(MacFavoritesCount.text(memos: some, hasMore: false) == "2")
    #expect(MacFavoritesCount.text(memos: some, hasMore: true) == "2+")
  }
}

@MainActor
@Suite("Mac server binding")
struct MacServerBindingTests {
  private func credentials(_ url: String) throws -> ConnectionCredentials {
    try #require(ConnectionCredentials(urlText: url, token: "t"))
  }

  private func fakeRoot() -> MacCompositionRoot {
    MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster())
  }

  private func switchServer(_ root: MacCompositionRoot, to url: String) {
    root.connectionForm.urlText = url
    root.connectionForm.tokenText = "token"
    root.connectionForm.save()
  }

  @Test("the capture stack's server key follows the saved connection, and is nil without one")
  func stackServerKey() throws {
    let alpha = try credentials("https://a.example.com")
    let beta = try credentials("https://b.example.com")
    let root = FileManager.default.temporaryDirectory.appending(path: "iris-mac-bind-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let log = MacTelemetry.makeDeviceLog(fake: true, credentials: InMemoryCredentialStore())
    let stack = MacCaptureStack.production(credentials: alpha, log: log, root: root)
    #expect(stack.serverKey == alpha.serverKey)
    stack.reconnect(beta)
    #expect(stack.serverKey == beta.serverKey && beta.serverKey != alpha.serverKey)
    stack.reconnect(nil)
    #expect(stack.serverKey == nil)
  }

  @Test("a History load that is still out when the connection changes is dropped: the old server's list never shows")
  func staleListAfterASwitch() async throws {
    let root = fakeRoot()
    let fake = try #require(root.fakeAPI)
    await SampleData.seed(fake)
    let old = root.history
    let gate = await fake.hold(.listMemos)
    let loading = Task { await old.load() }
    await gate.waitUntilHeld()
    switchServer(root, to: "https://other.example.com")
    #expect(root.history !== old)
    gate.release()
    await loading.value
    #expect(old.memos.isEmpty && !old.hasLoaded)
  }

  @Test("a memo created on another server than the one History reads is not inserted; one with no origin is")
  func insertByOrigin() async throws {
    let root = fakeRoot()
    switchServer(root, to: "https://other.example.com")
    let current = try credentials("https://other.example.com").serverKey
    let memo = Memo(
      id: "11111111-2222-4333-8444-555555555555", mode: .hermes, device: "mac", startedAt: .now, state: .received,
      createdAt: .now, updatedAt: .now)
    root.history.insert(memo, origin: "some-other-server")
    #expect(root.history.memos.isEmpty)
    root.history.insert(memo, origin: current)
    #expect(root.history.memos.map(\.id) == [memo.id])
  }
}
