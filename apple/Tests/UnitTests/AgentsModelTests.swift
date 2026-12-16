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
    model.settle()
    #expect(model.needsYou.map(\.ask.id) == ["ask-report"])
    #expect(model.done.map(\.ask.id) == ["ask-deploy", "ask-cleanup"])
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
