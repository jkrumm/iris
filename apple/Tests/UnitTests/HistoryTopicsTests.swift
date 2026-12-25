import Foundation
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("History topics")
struct HistoryTopicsTests {
  let client = FakeAPIClient(now: { MemoFactory.now })
  let model: HistoryModel

  init() {
    model = HistoryModel(client: client)
  }

  private func seed(_ memos: Memo...) async {
    for memo in memos { await client.seed(MemoFactory.detail(memo)) }
  }

  private func topic(_ name: String, emoji: String = "🗾") async throws -> Topic {
    let created = try await client.createTopic(CreateTopicRequest(name: name, emoji: emoji))
    await model.loadTopics()
    return created
  }

  @Test("a switch of server drops the topics and the open topic; the first load keeps them")
  func serverSwitch() async throws {
    var server = "a"
    let model = HistoryModel(client: client, serverKey: { server })
    let japan = try await topic("Japan")
    model.open(topic: japan.id)
    await model.loadTopics()
    await model.load()
    #expect(model.filters.topic == japan.id && !model.topics.topics.isEmpty)

    server = "b"
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listTopics)
    await model.load()
    await model.loadTopics()
    #expect(model.filters.topic == nil && model.topics.topics.isEmpty)
    let asked = await client.calls.compactMap {
      if case .listMemos(let query) = $0 { return query }
      return nil
    }
    #expect(asked.last?.topic == nil, "the new server is not asked for the old one's topic")
  }

  @Test("a reorder that fails half way shows the order the server has")
  func reorderFailsHalfWay() async throws {
    let first = try await topic("A")
    let second = try await topic("B")
    let gone = try await topic("C")
    try await client.deleteTopic(id: gone.id)

    // The deleted topic moves too, after one move has landed: its update is refused.
    await model.reorderTopics([second.id, gone.id, first.id])

    #expect(model.topics.topics == (try await client.topics()).items)
  }

  @Test("filing a chat files its whole conversation, puts the emoji on its row and counts it in the topic")
  func filing() async throws {
    await seed(
      MemoFactory.memo("a", age: 30, threadId: "t"), MemoFactory.memo("b", age: 20, threadId: "t"),
      MemoFactory.memo("c", age: 10, threadId: "c"))
    await model.load()
    let japan = try await topic("Japan")
    let row = try #require(model.memos.first { $0.id == "b" })
    #expect(model.topic(of: row) == nil)

    await model.file(row, in: japan)

    let filed = try #require(model.row(for: row))
    #expect(model.topic(of: filed)?.emoji == "🗾")
    #expect(try await client.memo(id: "a").memo.topicId == japan.id, "the thread's first turn is filed too")
    #expect(model.topics.topics.first?.count == 1)
    #expect(model.memos.first { $0.id == "c" }?.topicId == nil)
  }

  @Test(
    "a topic's list holds only what is filed there, chats and transcripts alike, and drops a chat that is taken out")
  func openedTopic() async throws {
    let japan = try await topic("Japan")
    await seed(
      MemoFactory.memo("a", age: 30, threadId: "a", topicId: japan.id),
      MemoFactory.memo("t", age: 20, mode: .transcribe, topicId: japan.id),
      MemoFactory.memo("c", age: 10, threadId: "c"))
    model.select(scope: .chats)
    model.open(topic: japan.id)
    await model.load()

    #expect(Set(model.memoIDs) == ["a", "t"], "the scope switch does not narrow a topic")
    #expect(model.openTopic?.id == japan.id)

    let filedChat = try #require(model.memos.first { $0.id == "a" })
    await model.unfile(filedChat)
    #expect(model.memoIDs == ["t"])
    #expect(try await client.memo(id: "a").memo.topicId == nil)

    model.open(topic: nil)
    await model.load()
    #expect(Set(model.memoIDs) == ["c", "a"], "Chats again once the topic is closed")
  }

  @Test("opening a topic drops the filters of the sheet, which the topic screen cannot show")
  func openingClearsTheSheetFilters() async throws {
    let japan = try await topic("Japan")
    model.filters.toggle(.archived)
    model.filters.toggleKind("task")
    #expect(model.filters.activeFilterCount == 2)

    model.open(topic: japan.id)

    #expect(model.filters.activeFilterCount == 0)
    #expect(model.filters.topic == japan.id)
  }

  @Test("a refused filing puts the row back and says so")
  func refusedFiling() async throws {
    await seed(MemoFactory.memo("a", age: 10, threadId: "a"))
    await model.load()
    let japan = try await topic("Japan")
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .fileMemo)

    let chat = try #require(model.memos.first)
    await model.file(chat, in: japan)

    #expect(model.memos.first?.topicId == nil)
    #expect(model.toast?.kind == .error)
  }

  @Test("a suggestion is accepted with one call and turned down for good with another")
  func suggestion() async throws {
    let japan = try await topic("Japan")
    await seed(MemoFactory.memo("a", age: 10, threadId: "a", suggestedTopic: japan.id))
    await model.load()
    let row = try #require(model.memos.first)
    #expect(model.suggestion(for: row)?.id == japan.id)

    await model.dismissSuggestion(for: row)
    let dismissed = try #require(model.memos.first)
    #expect(model.suggestion(for: dismissed) == nil)
    #expect(try await client.memo(id: "a").memo.suggestedTopic == nil, "the server turned it down")
    #expect(try await client.memo(id: "a").memo.topicId == nil, "nothing was filed")

    await client.suggest(topic: japan.id, forMemo: "a")
    await model.load()
    let reloaded = try #require(model.memos.first)
    await model.acceptSuggestion(for: reloaded)
    #expect(model.memos.first?.topicId == japan.id)
    #expect(model.memos.first?.suggestedTopic == nil)
  }

  @Test(
    "a name that is taken, empty or too long is refused before anything is sent; a new topic gets its emoji from its name"
  )
  func creating() async throws {
    _ = try await topic("Japan")
    #expect(model.problem(creating: " japan ") == .taken)
    #expect(model.problem(creating: "  ") == .empty)
    #expect(model.problem(creating: String(repeating: "x", count: 41)) == .tooLong)
    #expect(model.problem(creating: "Haus") == nil)

    let calls = await client.calls.count
    #expect(await model.createTopic(name: "japan") == nil)
    #expect(await client.calls.count == calls, "a refusal the screen knows is not sent")

    let created = try #require(await model.createTopic(name: "Garten"))
    #expect(created.emoji == "🌱")
    #expect(model.topics.topics.map(\.name) == ["Japan", "Garten"])
  }

  @Test(
    "renaming, changing the emoji and deleting a topic follow the server; deleting closes an open topic and frees its chats"
  )
  func managing() async throws {
    let japan = try await topic("Japan")
    await seed(MemoFactory.memo("a", age: 10, threadId: "a", topicId: japan.id))
    model.open(topic: japan.id)
    await model.load()

    await model.rename(japan, to: "Japan 2027")
    await model.setEmoji("✈️", of: japan)
    #expect(model.topics.topics.first?.name == "Japan 2027")
    #expect(model.topics.topics.first?.emoji == "✈️")
    #expect(try await client.topics().items.first?.name == "Japan 2027")

    await model.delete(japan)
    #expect(model.openTopic == nil && model.filters.topic == nil)
    #expect(model.topics.isEmpty)
    #expect(try await client.memo(id: "a").memo.topicId == nil)
    #expect(model.memoIDs == ["a"])
  }

  @Test("reordering gives each moved topic its new position")
  func reordering() async throws {
    let first = try await topic("Japan")
    let second = try await topic("Haus", emoji: "🏠")

    await model.reorderTopics([second.id, first.id])

    #expect(model.topics.topics.map(\.name) == ["Haus", "Japan"])
    #expect(try await client.topics().items.map(\.name) == ["Haus", "Japan"])
  }

  @Test("a topic that has no activity yet sorts after the ones that have")
  func chipOrder() async throws {
    let empty = try await topic("Leer")
    let used = try await topic("Japan")
    await seed(MemoFactory.memo("a", age: 10, threadId: "a", topicId: used.id))
    await model.loadTopics()
    #expect(model.topics.byActivity.map(\.id) == [used.id, empty.id])
  }
}
