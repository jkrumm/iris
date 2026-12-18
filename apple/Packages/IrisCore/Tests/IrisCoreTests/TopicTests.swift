import Foundation
import Testing

@testable import IrisCore

private let started = Date(timeIntervalSince1970: 1_773_480_000)
private let later = Date(timeIntervalSince1970: 1_773_490_000)

@Suite("Topics on the wire")
struct TopicWireTests {
  private func field(_ name: String, in body: Data) throws -> JSONValue? {
    guard case .object(let object) = try JSONDecoder().decode(JSONValue.self, from: body) else { return nil }
    return object[name]
  }

  @Test("topics(): GET /v1/topics decodes the fixture")
  func list() async throws {
    let server = StubServer { _ in try .json(fixture: "topics.list.response") }
    let list = try await server.makeClient().topics()
    #expect(list.items.map(\.name) == ["Lisbon trip", "House project"])
    #expect(list.items.map(\.count) == [3, 0])
    #expect(list.items[0].lastActivityAt != nil)
    #expect(list.items[1].lastActivityAt == nil)
    #expect(server.request?.method == "GET")
    #expect(server.request?.url.path == "/v1/topics")
  }

  @Test("createTopic sends the name and leaves out what is not set")
  func create() async throws {
    let server = StubServer { _ in try .json(201, fixture: "topics.create.response") }
    let topic = try await server.makeClient().createTopic(CreateTopicRequest(name: "Lisbon trip"))
    #expect(topic.name == "Lisbon trip")
    #expect(server.request?.method == "POST")
    #expect(server.request?.url.path == "/v1/topics")
    #expect(try field("name", in: #require(server.request).body) == .string("Lisbon trip"))
    #expect(try field("emoji", in: #require(server.request).body) == nil)
    #expect(try field("order", in: #require(server.request).body) == nil)
  }

  @Test("updateTopic PATCHes only the changed fields")
  func update() async throws {
    let server = StubServer { _ in try .json(fixture: "topics.update.response") }
    let topic = try await server.makeClient().updateTopic(id: "t1", request: UpdateTopicRequest(name: "Lisbon 2027"))
    #expect(topic.name == "Lisbon 2027")
    #expect(server.request?.method == "PATCH")
    #expect(server.request?.url.path == "/v1/topics/t1")
    #expect(try field("emoji", in: #require(server.request).body) == nil)
  }

  @Test("deleteTopic, fileMemo and unfileMemo use the item routes")
  func items() async throws {
    let deleted = StubServer { _ in .empty(204) }
    try await deleted.makeClient().deleteTopic(id: "t1")
    #expect(deleted.request?.method == "DELETE")
    #expect(deleted.request?.url.path == "/v1/topics/t1")

    let filed = StubServer { _ in .empty(204) }
    try await filed.makeClient().fileMemo(id: "m1", inTopic: "t1")
    #expect(filed.request?.method == "PUT")
    #expect(filed.request?.url.path == "/v1/topics/t1/items/m1")

    let unfiled = StubServer { _ in .empty(204) }
    try await unfiled.makeClient().unfileMemo(id: "m1", fromTopic: "t1")
    #expect(unfiled.request?.method == "DELETE")
    #expect(unfiled.request?.url.path == "/v1/topics/t1/items/m1")
  }

  @Test("The list query carries the topic, a create request its topicId")
  func queryAndCreate() async throws {
    #expect(ListMemosQuery(topic: "t1").queryItems.contains(URLQueryItem(name: "topic", value: "t1")))
    #expect(!ListMemosQuery().queryItems.contains { $0.name == "topic" })
    let query = ListMemosQuery(topic: "t1")
    let data = try IrisJSON.makeEncoder().encode(query)
    #expect(try IrisJSON.makeDecoder().decode(ListMemosQuery.self, from: data).topic == "t1")

    let server = StubServer { _ in try .json(201, fixture: "memos.create.response") }
    _ = try await server.makeClient().createMemo(
      CreateMemoRequest(id: "0b6d1f4e-3a52-4c1d-9f0e-7a2c5d8e1b34", mode: .hermes, startedAt: started, topicId: "t1"))
    #expect(try field("topicId", in: #require(server.request).body) == .string("t1"))
  }

  @Test("A memo keeps its topic and its suggestion across the wire, and omits them when there are none")
  func memoFields() throws {
    var memo = try IrisJSON.makeDecoder().decode(Memo.self, from: Contracts.fixtureData("memos.create.response"))
    #expect(memo.topicId == nil)
    #expect(memo.suggestedTopic == nil)
    memo.topicId = "t1"
    memo.suggestedTopic = "t2"
    let data = try IrisJSON.makeEncoder().encode(memo)
    let decoded = try IrisJSON.makeDecoder().decode(Memo.self, from: data)
    #expect(decoded.topicId == "t1")
    #expect(decoded.suggestedTopic == "t2")
    let plain = try IrisJSON.makeEncoder().encode(memo.withoutTopics)
    #expect(try field("topicId", in: plain) == nil)
    #expect(try field("suggestedTopic", in: plain) == nil)
  }
}

extension Memo {
  fileprivate var withoutTopics: Memo {
    var copy = self
    copy.topicId = nil
    copy.suggestedTopic = nil
    return copy
  }
}

@Suite("Topic index and emoji")
struct TopicIndexTests {
  private let japan = Topic(id: "j", name: "Japan", emoji: "🗾", order: 0, count: 2, lastActivityAt: started)
  private let house = Topic(id: "h", name: "Haus Umbau", emoji: "🏠", order: 1, count: 1, lastActivityAt: later)
  private let empty = Topic(id: "e", name: "Leer", emoji: "📁", order: 2)

  @Test("The chips run by last activity, an empty topic after the others")
  func byActivity() {
    let index = TopicIndex([empty, japan, house])
    #expect(index.byActivity.map(\.id) == ["h", "j", "e"])
  }

  @Test("A search matches names without case or umlauts")
  func matching() {
    let index = TopicIndex([japan, house, empty])
    #expect(index.matching("umbau").map(\.id) == ["h"])
    #expect(index.matching("JAP").map(\.id) == ["j"])
    #expect(index.matching("  ").count == 3)
    #expect(index.topic(named: "haus umbau")?.id == "h")
    #expect(index.topic(named: "Haus") == nil)
  }

  @Test("A suggestion shows only while the conversation is in no topic and the topic is known")
  func suggestion() throws {
    let index = TopicIndex([japan])
    var memo = try IrisJSON.makeDecoder().decode(Memo.self, from: Contracts.fixtureData("memos.create.response"))
    memo.suggestedTopic = "j"
    #expect(index.suggestion(for: memo)?.id == "j")
    memo.topicId = "h"
    #expect(index.suggestion(for: memo) == nil)
    memo.topicId = nil
    memo.suggestedTopic = "gone"
    #expect(index.suggestion(for: memo) == nil)
  }

  @Test("A new topic gets an emoji from its name, the folder otherwise")
  func emoji() {
    #expect(TopicEmoji.suggest(for: "Japan Reise") == "🗾")
    #expect(TopicEmoji.suggest(for: "Garten") == "🌱")
    #expect(TopicEmoji.suggest(for: "Etwas ganz anderes") == "📁")
    #expect(TopicEmoji.isSingleEmoji("✈️"))
    #expect(TopicEmoji.isSingleEmoji("🇯🇵"))
    #expect(!TopicEmoji.isSingleEmoji("ab"))
    #expect(!TopicEmoji.isSingleEmoji("a"))
    #expect(!TopicEmoji.isSingleEmoji(""))
  }
}

@Suite("FakeAPIClient topics")
struct FakeTopicTests {
  private func conversation(_ fake: FakeAPIClient) async throws {
    let first = Memo(
      id: "m1", mode: .hermes, device: "fake", startedAt: started, state: .notified, threadId: "th", createdAt: started,
      updatedAt: started)
    var second = first
    second.id = "m2"
    second.createdAt = later
    second.updatedAt = later
    await fake.seed(MemoDetail(memo: first, steps: []))
    await fake.seed(MemoDetail(memo: second, steps: []))
  }

  @Test("A topic is created, renamed, refused twice by name and deleted")
  func lifecycle() async throws {
    let fake = FakeAPIClient()
    let japan = try await fake.createTopic(CreateTopicRequest(name: " Japan ", emoji: "🗾"))
    #expect(japan.name == "Japan")
    await #expect(throws: APIError.self) { try await fake.createTopic(CreateTopicRequest(name: "japan")) }
    await #expect(throws: APIError.self) { try await fake.createTopic(CreateTopicRequest(name: "")) }
    let renamed = try await fake.updateTopic(id: japan.id, request: UpdateTopicRequest(name: "Japan 2027"))
    #expect(renamed.name == "Japan 2027")
    try await fake.deleteTopic(id: japan.id)
    #expect(try await fake.topics().items.isEmpty)
  }

  @Test("Filing a memo files its whole conversation, and the topic counts it once")
  func filing() async throws {
    let fake = FakeAPIClient()
    try await conversation(fake)
    let topic = try await fake.createTopic(CreateTopicRequest(name: "Japan"))
    try await fake.fileMemo(id: "m1", inTopic: topic.id)
    #expect(try await fake.memo(id: "m2").memo.topicId == topic.id)
    let listed = try #require(try await fake.topics().items.first)
    #expect(listed.count == 1)
    #expect(listed.lastActivityAt == later)
    let page = try await fake.listMemos(ListMemosQuery(topic: topic.id))
    #expect(Set(page.items.map(\.id)) == ["m1", "m2"])
    #expect(try await fake.listMemos(ListMemosQuery(topic: "unknown")).items.isEmpty)
  }

  @Test("Filing answers a suggestion, taking out turns it down, and deleting the topic frees the chats")
  func suggestion() async throws {
    let fake = FakeAPIClient()
    try await conversation(fake)
    let japan = try await fake.createTopic(CreateTopicRequest(name: "Japan"))
    await fake.suggest(topic: japan.id, forMemo: "m2")
    #expect(try await fake.memo(id: "m1").memo.suggestedTopic == japan.id)

    try await fake.unfileMemo(id: "m2", fromTopic: japan.id)
    #expect(try await fake.memo(id: "m1").memo.suggestedTopic == nil)
    #expect(try await fake.memo(id: "m1").memo.topicId == nil)

    await fake.suggest(topic: japan.id, forMemo: "m1")
    try await fake.fileMemo(id: "m1", inTopic: japan.id)
    let filed = try await fake.memo(id: "m2").memo
    #expect(filed.topicId == japan.id)
    #expect(filed.suggestedTopic == nil)

    try await fake.deleteTopic(id: japan.id)
    #expect(try await fake.memo(id: "m2").memo.topicId == nil)
  }

  @Test("A memo created with a topic is filed, one that continues a filed thread joins it, an unknown topic is a 404")
  func creating() async throws {
    let fake = FakeAPIClient()
    let japan = try await fake.createTopic(CreateTopicRequest(name: "Japan"))
    let filed = try await fake.createTextMemo(
      CreateTextMemoRequest(id: "t1", mode: .hermes, startedAt: started, text: "Hallo", topicId: japan.id))
    #expect(filed.topicId == japan.id)
    await #expect(throws: APIError.self) {
      try await fake.createMemo(CreateMemoRequest(id: "x", mode: .hermes, startedAt: started, topicId: "gone"))
    }
  }
}
