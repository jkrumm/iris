import Foundation
import IrisCore
import Testing

@testable import Iris

/// The rows History keeps between two starts. Every "start" is a new model and a new store on the same folder.
@MainActor
@Suite("History snapshot")
final class HistorySnapshotTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "iris-history-\(UUID().uuidString)")
  private let client = FakeAPIClient(now: { MemoFactory.now })

  deinit { try? FileManager.default.removeItem(at: folder) }

  private func store(_ server: String? = "a", delay: Duration = .milliseconds(10)) -> HistorySnapshotStore {
    HistorySnapshotStore(folder: folder, server: server, delay: delay)
  }

  private func model(
    _ client: FakeAPIClient, server: String = "a", hidden: Set<String> = [], snapshots: HistorySnapshotStore? = nil
  ) -> HistoryModel {
    HistoryModel(
      client: client, hiddenStore: InMemoryHiddenMemoStore(hidden), serverKey: { server },
      snapshots: snapshots ?? store(server))
  }

  private func seed(_ count: Int) async {
    for index in 0..<count {
      await client.seed(MemoFactory.detail(MemoFactory.memo("m\(index)", age: Double(index))))
    }
  }

  private var files: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path())) ?? []).sorted()
  }

  /// Runs the first start: the server's page is on disk after it.
  private func firstStart(rows: Int) async {
    let first = model(client)
    await first.load()
    await waitForCondition(seconds: 10) { await self.store().load(.all, server: "a")?.rows.count == rows }
  }

  /// A start whose server does not answer until the gate is released.
  private func unanswered(_ model: HistoryModel, by client: FakeAPIClient) async -> (
    gate: FakeAPIClient.Gate, load: Task<Void, Never>
  ) {
    let gate = await client.hold(.listMemos)
    let load = Task { await model.load() }
    #expect(await waitUntilHeld(gate))
    return (gate, load)
  }

  @Test("a start whose server never answers shows the first 50 rows of the last one, and says nothing is fresh")
  func showsTheLastRows() async {
    await seed(60)
    await firstStart(rows: 50)

    let second = model(client)
    let held = await unanswered(second, by: client)
    #expect(second.memos.map(\.id) == (0..<50).map { "m\($0)" })
    #expect(second.savedAt != nil && !second.hasLoaded && second.loadedAt == nil && second.freshAsOf == nil)
    #expect(!second.hasMorePages, "no cursor is kept")

    held.gate.release()
    await held.load.value
    #expect(second.savedAt == nil && second.hasLoaded && second.hasMorePages && second.memos.count == 50)
  }

  @Test("a start without a connection keeps the saved rows after the failure")
  func offline() async throws {
    await seed(3)
    await firstStart(rows: 3)
    let second = model(client)
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listMemos)
    await second.load()
    #expect(second.memos.count == 3 && second.loadFailed && !second.hasLoaded)
    // Saved rows, not the error page; the offline line carries the failure, so no toast.
    let at = try #require(second.savedAt)
    #expect(second.listState == .saved(at: at) && second.offlineSince == at && second.toast == nil)
    await second.load()
    #expect(second.listState == .ready && second.offlineSince == nil)
  }

  @Test("the rows of another server are not shown")
  func otherServer() async {
    await seed(3)
    await firstStart(rows: 3)
    let second = model(client, server: "b")
    let held = await unanswered(second, by: client)
    #expect(second.memos.isEmpty && second.savedAt == nil)
    held.gate.release()
    await held.load.value
  }

  @Test("a memo hidden on this device is not among the saved rows shown")
  func hiddenRow() async {
    await seed(3)
    await firstStart(rows: 3)
    let second = model(client, hidden: ["m1"])
    let held = await unanswered(second, by: client)
    #expect(second.memos.map(\.id) == ["m0", "m2"])
    held.gate.release()
    await held.load.value
  }

  @Test("saved rows that arrive after the server's page change nothing")
  func lateRestore() async throws {
    await seed(3)
    await firstStart(rows: 3)
    let saved = try #require(await store().load(.all, server: "a"))
    let other = FakeAPIClient(now: { MemoFactory.now })
    await other.seed(MemoFactory.detail(MemoFactory.memo("new")))
    let second = model(other, snapshots: store(delay: .seconds(60)))
    await second.load()
    second.show(saved: saved, for: second.filters)
    #expect(second.memos.map(\.id) == ["new"] && second.savedAt == nil)
  }

  @Test("a saved conversation the server no longer lists goes with the first page, and its unread count with it")
  func deletedElsewhere() async {
    let turns = [MemoFactory.memo("p", age: 120, threadId: "p"), MemoFactory.memo("q", age: 60, threadId: "p")]
    for memo in turns { await client.seed(MemoFactory.detail(memo)) }
    await client.seed(
      ThreadDetail(
        thread: MemoThread(
          id: "p", kind: "hermes", title: "Weekly report", createdAt: turns[0].createdAt,
          updatedAt: turns[1].updatedAt, lastMemoId: "q", unread: 2), memos: turns, messages: []))
    await client.seed(MemoFactory.detail(MemoFactory.memo("kept")))
    await firstStart(rows: 2)

    let now = FakeAPIClient(now: { MemoFactory.now })
    await now.seed(MemoFactory.detail(MemoFactory.memo("kept")))
    let second = model(now)
    let held = await unanswered(second, by: now)
    #expect(second.memos.map(\.id) == ["kept", "q"] && second.unreadChats == 1)
    held.gate.release()
    await held.load.value
    #expect(second.memos.map(\.id) == ["kept"] && second.unreadChats == 0)
  }

  @Test("a server change while a save waits leaves no file, and a save for the old server that comes later is dropped")
  func serverChange() async throws {
    await seed(3)
    await firstStart(rows: 3)
    #expect(files == ["history-all.json"])
    let snapshots = store(delay: .seconds(60))
    let second = model(client, snapshots: snapshots)
    await client.seed(MemoFactory.detail(MemoFactory.memo("newer", age: -1)))
    await second.load()
    await waitForCondition(seconds: 10) { await snapshots.load(.all, server: "a")?.rows.count == 4 }
    let waiting = try #require(await snapshots.load(.all, server: "a"))

    await snapshots.use(server: "b")
    await snapshots.save(waiting, scope: .all)
    await snapshots.flush()
    #expect(files.isEmpty)
  }

  @Test("a search is not saved: the file keeps the whole list")
  func searchIsNotSaved() async {
    await seed(3)
    let searching = model(client)
    searching.filters.searchText = "memo m1"
    await searching.load()
    #expect(searching.memos.map(\.id) == ["m1"])
    searching.filters.searchText = ""
    await searching.load()
    await waitForCondition(seconds: 10) { await self.store().load(.all, server: "a") != nil }
    #expect(await store().load(.all, server: "a")?.rows.count == 3)
    #expect(files == ["history-all.json"])
  }

  @Test("a deleted row leaves the file too")
  func deletedHere() async throws {
    await seed(3)
    let first = model(client)
    await first.load()
    await first.delete(try #require(first.memos.first))
    await waitForCondition(seconds: 10) {
      await self.store().load(.all, server: "a")?.rows.map(\.id) == ["m1", "m2"]
    }
  }

  @Test("a file that cannot be read is no snapshot")
  func unreadable() async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{".utf8).write(to: folder.appending(path: "history-all.json"))
    #expect(await store().load(.all, server: "a") == nil)
  }
}
