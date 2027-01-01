import Foundation
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("History scope")
struct HistoryScopeTests {
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    // swiftlint:disable:next force_unwrapping - a literal the test wrote, a wrong one should crash the run
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }()

  private let day: TimeInterval = 86_400
  let client = FakeAPIClient(now: { MemoFactory.now })

  private func seed(_ memos: Memo...) async {
    for memo in memos { await client.seed(MemoFactory.detail(memo)) }
  }

  private func ids(_ sections: [HistoryListSection]) -> [[String]] {
    sections.map { $0.memos.map(\.id) }
  }

  // MARK: Order

  @Test("in Chats the running conversations come first, then the favorites as Pinned, then the days")
  func chatsOrder() {
    let memos = [
      MemoFactory.memo("fav-running", age: 1, state: .received, favorite: true),
      MemoFactory.memo("running", age: 5, state: .acted),
      MemoFactory.memo("today", age: 10),
      MemoFactory.memo("fav", age: 100, favorite: true),
      MemoFactory.memo("old", age: 3 * day),
    ]
    let sections = HistoryListSection.arrange(memos, scope: .chats, calendar: calendar)
    #expect(ids(sections) == [["fav-running", "running"], ["fav"], ["today"], ["old"]])
    #expect(
      Array(sections.map(\.kind).prefix(2)) == [HistoryListSection.Kind.running, .pinned],
      "a running favorite is listed once, as running")
    #expect(Set(sections.map(\.id)).count == sections.count)
    #expect(sections[0].title() == "Running" && sections[1].title() == "Pinned")
  }

  @Test("a take that has not ended stays in its day, never above the favorites")
  func receivingIsNoRunningRow() {
    let memos = [MemoFactory.memo("take", age: 1, state: .receiving), MemoFactory.memo("fav", age: 5, favorite: true)]
    let sections = HistoryListSection.arrange(memos, scope: .chats, calendar: calendar)
    #expect(ids(sections) == [["fav"], ["take"]])
  }

  @Test("Transcripts, All and a search are the days alone")
  func otherScopesAreDays() {
    let memos = [
      MemoFactory.memo("a", age: 1, state: .acted), MemoFactory.memo("b", age: 5, favorite: true),
      MemoFactory.memo("c", age: 2 * day),
    ]
    for scope in [HistoryScope.transcripts, .all] {
      let sections = HistoryListSection.arrange(memos, scope: scope, calendar: calendar)
      #expect(ids(sections) == [["a", "b"], ["c"]])
    }
  }

  @Test("every memo lands in exactly one section")
  func eachMemoOnce() {
    var memos: [Memo] = []
    for index in 0..<40 {
      let state: MemoState = index % 7 == 0 ? .transcribed : .notified
      let age = TimeInterval(index) * 20_000
      memos.append(MemoFactory.memo("m\(index)", age: age, state: state, favorite: index % 5 == 0))
    }
    let sections = HistoryListSection.arrange(memos, scope: .chats, calendar: calendar)
    let listed: [String] = sections.flatMap { $0.memos.map { $0.id } }
    #expect(listed.sorted() == memos.map { $0.id }.sorted())
  }

  // MARK: The switch

  @Test("the switch reads and writes the store, so a relaunch starts where it ended")
  func rememberedSwitch() {
    let store = InMemoryHistoryScopeStore(.chats)
    let model = HistoryModel(client: client, scopeStore: store)
    #expect(model.filters.scope == .chats)
    model.select(scope: .transcripts)
    #expect(model.filters.scope == .transcripts && store.load() == .transcripts)
    #expect(HistoryModel(client: client, scopeStore: store).filters.scope == .transcripts, "the relaunch")
    #expect(HistoryModel(client: client).filters.scope == .all, "a model with no store shows everything")
  }

  @Test("the first start is Chats, and a saved choice or a launch argument is read back")
  func defaultsStore() {
    let suite = "iris.test.history-scope.\(UUID().uuidString)"
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let store = UserDefaultsHistoryScopeStore(suiteName: suite)
    #expect(store.load() == .chats)
    store.save(.transcripts)
    #expect(store.load() == .transcripts)
    UserDefaults(suiteName: suite)?.set("nonsense", forKey: UserDefaultsHistoryScopeStore.key)
    #expect(store.load() == .chats, "an unknown value is the first start")
  }

  @Test("each scope lists its own kind, and the scope reaches the server query")
  func scopesList() async {
    await seed(
      MemoFactory.memo("chat", age: 10), MemoFactory.memo("note", age: 20, mode: .transcribe, transcript: "Notiz"))
    let model = HistoryModel(client: client, scopeStore: InMemoryHistoryScopeStore(.chats))
    await model.load()
    #expect(model.memoIDs == ["chat"])
    #expect(model.filters.query().transcripts == .exclude)

    model.select(scope: .transcripts)
    await model.load()
    #expect(model.memoIDs == ["note"])
    #expect(model.filters.query().transcripts == .only)

    model.select(scope: .all)
    await model.load()
    #expect(model.memoIDs == ["chat", "note"])
    #expect(model.filters.query().transcripts == nil)
    #expect(model.filters.activeFilterCount == 0, "the switch is no filter of the sheet")
  }

  @Test("a search covers both kinds whatever the switch says, and a hit says which kind it is")
  func searchAcrossKinds() async {
    await seed(
      MemoFactory.memo("chat", age: 10, transcript: "Tomaten kaufen"),
      MemoFactory.memo("note", age: 20, mode: .transcribe, transcript: "Tomaten sind rot"),
      MemoFactory.memo("other", age: 30, transcript: "Brot"))
    let model = HistoryModel(client: client, scopeStore: InMemoryHistoryScopeStore(.chats))
    model.filters.searchText = "Tomaten"
    await model.load()
    #expect(model.memoIDs == ["chat", "note"])
    #expect(model.filters.query().transcripts == nil)
    #expect(model.memos.map(\.historyKindName) == ["Chat", "Transcript"])
    #expect(model.filters.scope == .chats, "the switch itself stays where it was")

    model.filters.searchText = ""
    await model.load()
    #expect(model.memoIDs == ["chat", "other"])
  }

  @Test("a transcript's flag change never puts it into the Chats list")
  func matchesFollowsTheScope() {
    var filters = HistoryFilters()
    filters.scope = .chats
    let note = MemoFactory.memo("note", mode: .transcribe)
    #expect(!filters.matches(note) && filters.matches(MemoFactory.memo("chat")))
    filters.scope = .transcripts
    #expect(filters.matches(note) && !filters.matches(MemoFactory.memo("chat")))
    filters.searchText = "x"
    #expect(filters.matches(note) && filters.matches(MemoFactory.memo("chat")), "a search lifts the scope")
  }

  // MARK: The toast

  @Test("a transcript that finishes under Chats says so once, and Show switches to Transcripts")
  func newTranscriptToast() async {
    let model = HistoryModel(client: client, scopeStore: InMemoryHistoryScopeStore(.chats))
    await model.load()
    let running = MemoFactory.memo("note", state: .transcribed, mode: .transcribe)
    await seed(running)
    await model.handle(.memoUpdated(MemoEvent(id: "note", state: .transcribed, at: MemoFactory.now)))
    #expect(model.toast == nil, "still running: nothing to announce")
    #expect(model.memoIDs.isEmpty, "and it is not a Chats row")

    var done = running
    done.state = .notified
    await seed(done)
    await model.handle(.memoUpdated(MemoEvent(id: "note", state: .notified, at: MemoFactory.now)))
    #expect(model.toast?.kind.isNewTranscript == true)
    #expect(model.toast?.kind.actionTitle == "Show")

    model.showTranscripts()
    #expect(model.toast == nil && model.filters.scope == .transcripts)
    await model.load()
    #expect(model.memoIDs == ["note"])

    model.select(scope: .chats)
    await model.handle(.memoUpdated(MemoEvent(id: "note", state: .notified, at: MemoFactory.now)))
    #expect(model.toast == nil, "an update of a transcript already announced is no news")
  }

  @Test("no toast under Transcripts or All, for a failed transcript, or for one first seen finished")
  func noToastElsewhere() async {
    for scope in [HistoryScope.transcripts, .all] {
      let model = HistoryModel(client: client, scopeStore: InMemoryHistoryScopeStore(scope))
      await seed(MemoFactory.memo("a", state: .transcribed, mode: .transcribe))
      await model.handle(.memoUpdated(MemoEvent(id: "a", state: .transcribed, at: MemoFactory.now)))
      await seed(MemoFactory.memo("a", state: .notified, mode: .transcribe))
      await model.handle(.memoUpdated(MemoEvent(id: "a", state: .notified, at: MemoFactory.now)))
      #expect(model.toast == nil)
    }
    let chats = HistoryModel(client: client, scopeStore: InMemoryHistoryScopeStore(.chats))
    await seed(MemoFactory.memo("f", state: .transcribed, mode: .transcribe))
    await chats.handle(.memoUpdated(MemoEvent(id: "f", state: .transcribed, at: MemoFactory.now)))
    await seed(MemoFactory.memo("f", state: .failed, mode: .transcribe, failedStep: .transcribe))
    await chats.handle(.memoUpdated(MemoEvent(id: "f", state: .failed, at: MemoFactory.now)))
    await seed(MemoFactory.memo("old", state: .notified, mode: .transcribe))
    await chats.handle(.memoUpdated(MemoEvent(id: "old", state: .notified, at: MemoFactory.now)))
    #expect(chats.toast == nil)
  }

  // MARK: Unread

  @Test("a finished chat newer than the baseline is unread until it is opened, and that is remembered")
  func unread() {
    let baseline = MemoFactory.now.addingTimeInterval(-1_000)
    let store = InMemoryHistorySeenStore(HistorySeen(baseline: baseline, ids: []))
    let model = HistoryModel(client: client, seenStore: store)
    let fresh = MemoFactory.memo("fresh", age: 10)
    #expect(model.isUnread(fresh))
    #expect(!model.isUnread(MemoFactory.memo("old", age: 5_000)), "before the baseline")
    #expect(!model.isUnread(MemoFactory.memo("note", age: 10, mode: .transcribe)), "a transcript has no answer to read")
    #expect(!model.isUnread(MemoFactory.memo("running", age: 10, state: .acted)))
    #expect(!model.isUnread(MemoFactory.memo("done", age: 10, done: true)))

    model.markSeen("fresh")
    #expect(!model.isUnread(fresh))
    #expect(!HistoryModel(client: client, seenStore: store).isUnread(fresh), "the relaunch")
    #expect(store.load()?.baseline == baseline)
  }

  @Test("the seen list keeps the newest ids only")
  func seenIsBounded() {
    var seen = HistorySeen(baseline: .distantPast, ids: [])
    for index in 0..<(HistorySeen.limit + 20) { seen.insert("m\(index)") }
    seen.insert("m\(HistorySeen.limit + 19)")
    #expect(seen.ids.count == HistorySeen.limit)
    #expect(seen.ids.first == "m20" && seen.ids.last == "m\(HistorySeen.limit + 19)")
  }
}
