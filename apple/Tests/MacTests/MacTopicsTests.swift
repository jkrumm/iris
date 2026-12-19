import Foundation
import IrisCore
import Testing

@testable import IrisMac

@MainActor
@Suite("Mac topics")
struct MacTopicsTests {
  /// A history model over the fake server with the sample memos and two topics, loaded.
  private func loadedModel() async -> (HistoryModel, FakeAPIClient) {
    let api = FakeAPIClient()
    await SampleData.seed(api)
    await api.seed(Topic(id: "japan", name: "Japan", emoji: "🗾", order: 0))
    await api.seed(Topic(id: "haus", name: "Haus", emoji: "🏠", order: 1))
    let model = HistoryModel(client: api)
    await model.load()
    await model.loadTopics()
    return (model, api)
  }

  private func fileCalls(_ api: FakeAPIClient) async -> [String] {
    await api.calls.compactMap { call in
      guard case .fileMemo(let id, let topicID) = call else { return nil }
      return "\(id)>\(topicID)"
    }
  }

  @Test("a topic scope narrows the list to the topic, chats and transcripts alike, and the next scope lets it go")
  func scopeNarrows() {
    var filters = HistoryFilters()
    filters.scope = .chats
    MacLibraryScope.chats.apply(to: &filters)
    #expect(filters.effectiveScope == .chats)
    MacLibraryScope.topic("japan").apply(to: &filters)
    #expect(filters.topic == "japan" && filters.query().topic == "japan" && filters.effectiveScope == .all)
    MacLibraryScope.chats.apply(to: &filters)
    #expect(filters.topic == nil && filters.query().topic == nil && filters.effectiveScope == .chats)
    #expect(MacLibraryScope.plain.count == 4 && !MacLibraryScope.plain.contains(.topic("japan")))
  }

  @Test("dropping a chat on a topic files it, and a second drop on the same topic does nothing")
  func dropFilesTheChat() async throws {
    let (model, api) = await loadedModel()
    let japan = try #require(model.topics.topic(id: "japan"))
    let row = try #require(model.memos.first { $0.mode == .hermes && $0.topicId == nil })

    #expect(await MacTopicDrop.file([row.rowID], in: japan, model: model))
    #expect(model.row(for: row)?.topicId == "japan")
    #expect(model.topics.topic(id: "japan")?.count == 1)
    #expect(await fileCalls(api) == ["\(row.id)>japan"])

    #expect(await MacTopicDrop.file([row.rowID], in: japan, model: model) == false)
    #expect(await MacTopicDrop.file(["not a memo"], in: japan, model: model) == false)
    #expect(await fileCalls(api).count == 1)
  }

  @Test("a name another topic holds is refused: the sidebar keeps the old name and says why")
  func renameRefused() async throws {
    let (model, api) = await loadedModel()
    let haus = try #require(model.topics.topic(id: "haus"))
    await model.rename(haus, to: " japan ")
    #expect(model.topics.topic(id: "haus")?.name == "Haus")
    #expect(model.toast?.message == TopicNameProblem.taken.message)
    let updates = await api.calls.filter { if case .updateTopic = $0 { true } else { false } }
    #expect(updates.isEmpty)

    await model.rename(haus, to: "Wohnung")
    #expect(model.topics.topic(id: "haus")?.name == "Wohnung")
  }

  @Test("dragging the second topic first sends each moved topic its new place")
  func reorder() async throws {
    let (model, api) = await loadedModel()
    await model.reorderTopics(["haus", "japan"])
    #expect(model.topics.topics.map(\.id) == ["haus", "japan"])
    let moves = await api.calls.compactMap { call -> String? in
      guard case .updateTopic(let id, let request) = call else { return nil }
      return "\(id)=\(request.order ?? -1)"
    }
    #expect(moves == ["haus=0", "japan=1"])
  }

  @Test("the fake composition seeds two topics, a chat in each and one suggestion")
  func demoTopics() async throws {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster())
    root.begin()
    let window = root.windowHistory
    // The window is closed in a test, so nothing but these reads loads its list.
    #expect(
      await eventually {
        await window.load()
        await window.loadTopics()
        return window.topics.topics.count == 2 && window.topics.topics.allSatisfy { $0.count == 1 }
      })
    #expect(window.topics.topics.map(\.name) == ["Japan", "Haus"])
    #expect(window.memos.contains { window.suggestion(for: $0) != nil })
  }
}
