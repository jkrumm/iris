import Foundation
import IrisCore
import Testing

@testable import Iris

@MainActor
@Suite("The Agents tab's model")
struct AgentsModelTests {
  private func model(
    _ client: FakeAPIClient, snapshots: AgentsSnapshotStore = AgentsSnapshotStore(),
    hidden: any HiddenMemoStore = InMemoryHiddenMemoStore()
  ) -> AgentsModel {
    AgentsModel(client: client, snapshots: snapshots, hiddenStore: hidden)
  }

  private func seeded() async -> FakeAPIClient {
    let client = FakeAPIClient()
    await SampleData.seedAgents(client, now: Date())
    return client
  }

  @Test("Open asks come earliest deadline first and only they count for the badge")
  func ordersAndCounts() async {
    let model = model(await seeded())
    await model.load()
    #expect(model.needsYou.map(\.ask.id) == ["ask-deploy", "ask-report"])
    #expect(model.mostUrgentID == "ask-deploy")
    #expect(model.openCount == 2)
    #expect(model.done.map(\.ask.id) == ["ask-cleanup"])
  }

  @Test("An answered ask leaves the badge at once and moves under Done when the screen is left")
  func answering() async {
    let model = model(await seeded())
    await model.load()
    await model.needsYou.first?.choose("now")
    #expect(model.openCount == 1)
    #expect(model.needsYou.map(\.ask.id) == ["ask-deploy", "ask-report"])
    model.leave()
    #expect(model.needsYou.map(\.ask.id) == ["ask-report"])
    #expect(model.done.map(\.ask.id) == ["ask-deploy", "ask-cleanup"])
  }

  @Test("An ask answered on another device goes straight under Done")
  func closedElsewhere() async throws {
    let client = await seeded()
    let model = model(client)
    await model.load()
    _ = try await client.answerAsk(id: "ask-deploy", request: AnswerAskRequest(option: "now"))
    await model.load()
    #expect(model.needsYou.map(\.ask.id) == ["ask-report"])
    #expect(model.done.map(\.ask.id).first == "ask-deploy")
  }

  @Test("An answer that lands after the screen was left goes straight under Done")
  func landsAfterLeaving() async {
    let client = await seeded()
    let model = model(client)
    await model.load()
    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    await model.needsYou.first?.choose("now")
    model.leave()
    await model.load()
    #expect(model.needsYou.map(\.ask.id) == ["ask-report"])
    #expect(model.done.map(\.ask.id).first == "ask-deploy")
  }

  @Test("A list read before the answer does not reopen an answered card")
  func staleList() async throws {
    let model = model(await seeded())
    await model.load()
    let card = try #require(model.needsYou.first)
    let stale = card.ask
    await card.choose("now")
    await card.update(stale)
    #expect(card.ask.state == .answered)
    #expect(model.openCount == 1)
  }

  @Test("Another server drops what is shown; the same one keeps it")
  func serverChange() async {
    let model = AgentsModel(client: await seeded(), server: "one")
    await model.load()
    await model.use(server: "one")
    #expect(model.openCount == 2)
    await model.use(server: "two")
    #expect(model.openCount == 0 && model.visiblePins.isEmpty && model.loadedAt == nil)
  }

  @Test("Without a connection the last state is shown, marked offline")
  func offline() async {
    let snapshots = AgentsSnapshotStore()
    let client = await seeded()
    await model(client, snapshots: snapshots).load()

    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listAsks)
    let later = model(client, snapshots: snapshots)
    await later.load()
    #expect(later.isOffline)
    #expect(later.openCount == 2)
    #expect(later.visiblePins.count == 2)
    #expect(later.loadedAt != nil)
  }

  @Test("A snapshot of another server is not shown, and only a fetched list counts as fetched")
  func snapshotIsOfOneServer() async {
    let snapshots = AgentsSnapshotStore()
    let client = await seeded()
    let first = AgentsModel(client: client, snapshots: snapshots, server: "one")
    await first.load()
    #expect(first.fetchedAt != nil)

    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listAsks)
    let other = AgentsModel(client: client, snapshots: snapshots, server: "two")
    await other.load()
    #expect(other.isOffline && other.openCount == 0 && other.loadedAt == nil && other.fetchedAt == nil)

    await client.enqueueFailure(.transport(.notConnectedToInternet), for: .listAsks)
    let same = AgentsModel(client: client, snapshots: snapshots, server: "one")
    await same.load()
    #expect(same.isOffline && same.openCount == 2 && same.loadedAt != nil && same.fetchedAt == nil)
  }

  @Test(
    "A pin that cannot be had shows its line and the asks still arrive; a lost connection does not",
    arguments: [APIError.decoding("unknown show type"), .unexpectedStatus(500)])
  func failedPin(failure: APIError) async {
    let client = await seeded()
    await client.enqueueFailure(failure, for: .pin)
    let loaded = model(client)
    await loaded.load()
    #expect(!loaded.isOffline && loaded.openCount == 2)
    #expect(loaded.visiblePins.count == 2)
    #expect(loaded.visiblePins.filter { $0.content == nil }.count == 1)

    await client.enqueueFailure(.transport(.networkConnectionLost), for: .pin)
    let lost = model(client)
    await lost.load()
    #expect(lost.isOffline)
  }

  @Test("A hidden pin stays hidden on this device until it is restored")
  func hiding() async {
    let store = InMemoryHiddenMemoStore()
    let client = await seeded()
    let first = model(client, hidden: store)
    await first.load()
    first.hide("usage")
    #expect(first.visiblePins.map(\.key) == ["builds"])

    let relaunched = model(client, hidden: store)
    await relaunched.load()
    #expect(relaunched.hiddenPins.map(\.key) == ["usage"])
    relaunched.restore("usage")
    #expect(relaunched.visiblePins.count == 2)
  }
}
