import Foundation
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("Lists asked for once at a time", .timeLimit(.minutes(1)))
struct JoinedListLoadTests {
  private let client = FakeAPIClient(now: { MemoFactory.now })

  private func lists() async -> Int {
    await client.calls.count { if case .listMemos = $0 { true } else { false } }
  }

  private func askLists() async -> Int {
    await client.calls.count { if case .asks = $0 { true } else { false } }
  }

  private func seed(_ id: String, age: Double = 10, transcript: String = "hello") async {
    await client.seed(MemoFactory.detail(MemoFactory.memo(id, age: age, transcript: transcript)))
  }

  @Test("the start's load and the view's are one request, the stream's ready a second one, for lists and questions")
  func startThenReady() async {
    await seed("a")
    let history = HistoryModel(client: client)
    let agents = AgentsModel(client: client)
    async let rootList: Void = history.load(joins: true)
    async let viewList: Void = history.load(joins: true)
    async let rootAsks: Void = agents.load(joins: true)
    async let viewAsks: Void = agents.load(joins: true)
    async let frontAsks: Void = agents.load(joins: true)
    _ = await (rootList, viewList, rootAsks, viewAsks, frontAsks)
    await history.handle(.ready)
    await agents.handle(.ready)
    #expect(await lists() == 2)
    #expect(await askLists() == 2)
  }

  @Test("two loads with equal filters at once: one request, both see the rows")
  func equalLoadsShare() async {
    await seed("a")
    let model = HistoryModel(client: client)
    let gate = await client.hold(.listMemos)
    let first = Task { await model.load(joins: true) }
    guard await waitUntilHeld(gate) else { return }
    let second = Task {
      await model.load(joins: true)
      return model.memos.map(\.id)
    }
    gate.release()
    await first.value
    #expect(await second.value == ["a"])
    #expect(!model.isLoading)
    #expect(await lists() == 1)
  }

  @Test("a pull to refresh during a load asks again, and the second answer shows")
  func pullDuringLoad() async {
    await seed("a")
    let model = HistoryModel(client: client)
    let gate = await client.hold(.listMemos)
    let first = Task { await model.load(joins: true) }
    guard await waitUntilHeld(gate) else { return }
    await seed("b", age: 1)
    await model.load(fromTop: true)
    #expect(model.memos.map(\.id) == ["b", "a"])
    gate.release()
    await first.value
    #expect(model.memos.map(\.id) == ["b", "a"])
    #expect(await lists() == 2)
  }

  @Test("a post landing during a load asks again")
  func postDuringLoad() async {
    await seed("a")
    let model = HistoryModel(client: client)
    let gate = await client.hold(.listMemos)
    let first = Task { await model.load(joins: true) }
    guard await waitUntilHeld(gate) else { return }
    await seed("b", age: 1)
    await model.handle(.threadUpdated(ThreadEvent(id: "a", unread: 1)))
    #expect(model.memos.map(\.id) == ["b", "a"])
    gate.release()
    await first.value
    #expect(model.memos.map(\.id) == ["b", "a"])
    #expect(await lists() == 2)
  }

  @Test("a filter change during a load shows the new filter's rows")
  func filterChangeDuringLoad() async {
    await seed("a", transcript: "tomatoes")
    await seed("b", age: 1, transcript: "milk")
    let model = HistoryModel(client: client)
    let gate = await client.hold(.listMemos)
    let first = Task { await model.load(joins: true) }
    guard await waitUntilHeld(gate) else { return }
    model.filters.searchText = "tomatoes"
    await model.load(joins: true)
    gate.release()
    await first.value
    #expect(model.memos.map(\.id) == ["a"])
    #expect(await lists() == 2)
  }

  @Test("one caller cancelled: the other still gets the rows")
  func cancelledCaller() async {
    await seed("a")
    let model = HistoryModel(client: client)
    let gate = await client.hold(.listMemos)
    let first = Task { await model.load(joins: true) }
    guard await waitUntilHeld(gate) else { return }
    let second = Task { await model.load(joins: true) }
    for _ in 0..<20 { await Task.yield() }
    first.cancel()
    gate.release()
    await second.value
    #expect(model.memos.map(\.id) == ["a"])
    #expect(await lists() == 1)
  }
}
