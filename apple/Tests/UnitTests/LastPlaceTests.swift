import Foundation
import IrisCore
import Testing

@testable import Iris

private struct Offline: Error {}

@MainActor
@Suite("LastPlace")
struct LastPlaceTests {
  private let now = MemoFactory.now

  private func keeping(_ store: InMemoryLastPlaceStore, server: String?, at date: Date) -> PlaceKeeping {
    PlaceKeeping(store: store, server: { server }, now: { date })
  }

  @Test("the place of the same server is found again, one of another server is not")
  func otherServer() {
    let store = InMemoryLastPlaceStore()
    keeping(store, server: "a", at: now).keep(section: "history", conversationID: "m1")
    #expect(keeping(store, server: "a", at: now).recent()?.conversationID == "m1")
    #expect(keeping(store, server: "b", at: now).recent() == nil)
    #expect(keeping(store, server: nil, at: now).recent() == nil)
  }

  @Test("a place is opened for 24 hours", arguments: [(23.0, true), (25.0, false)])
  func age(hours: Double, opens: Bool) {
    let store = InMemoryLastPlaceStore()
    keeping(store, server: "a", at: now).keep(section: "history", conversationID: "m1")
    #expect((keeping(store, server: "a", at: now.addingTimeInterval(hours * 3600)).recent() != nil) == opens)
  }

  @Test("the value survives the store it was written with")
  func persisted() {
    let suite = "iris.test.lastPlace.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let place = LastPlace(section: "agents", conversationID: "m1", listScope: .chats, savedAt: now)
    UserDefaultsLastPlaceStore(suiteName: suite).save(place, server: "a")
    #expect(UserDefaultsLastPlaceStore(suiteName: suite).load(server: "a") == place)
  }

  @Test("the stored value is one per server")
  func onePerServer() {
    let suite = "iris.test.lastPlace.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let first = LastPlace(section: "chats", conversationID: "m1", listScope: .transcripts, savedAt: now)
    let second = LastPlace(section: "archive", conversationID: nil, listScope: .all, savedAt: now)
    UserDefaultsLastPlaceStore(suiteName: suite).save(first, server: "a")
    UserDefaultsLastPlaceStore(suiteName: suite).save(second, server: "b")
    #expect(UserDefaultsLastPlaceStore(suiteName: suite).load(server: "a") == first)
    #expect(UserDefaultsLastPlaceStore(suiteName: suite).load(server: "b") == second)
  }

  @Test("a row is opened without a fetch, a memo no row holds is fetched")
  func found() async {
    let memo = MemoFactory.memo("m1")
    let row = await LastPlaceRestore.conversation(
      "m1", local: { _ in memo }, fetch: { _ in throw Offline() }, isOvertaken: { false })
    #expect(row == memo)
    let fetched = await LastPlaceRestore.conversation(
      "m1", local: { _ in nil }, fetch: { _ in memo }, isOvertaken: { false })
    #expect(fetched == memo)
  }

  @Test("a deleted memo, or an unknown one without a connection, is not opened")
  func gone() async {
    var deleted = MemoFactory.memo("m1")
    deleted.deletedAt = now
    let memo = deleted
    let dropped = await LastPlaceRestore.conversation(
      "m1", local: { _ in nil }, fetch: { _ in memo }, isOvertaken: { false })
    #expect(dropped == nil)
    let offline = await LastPlaceRestore.conversation(
      "m1", local: { _ in nil }, fetch: { _ in throw Offline() }, isOvertaken: { false })
    #expect(offline == nil)
    #expect(await LastPlaceRestore.isGone("m1", fetch: { _ in memo }))
    let missing = APIError.server(status: 404, body: ErrorBody(error: .badRequest, message: "gone"))
    #expect(await LastPlaceRestore.isGone("m1", fetch: { _ in throw missing }))
    #expect(await LastPlaceRestore.isGone("m1", fetch: { _ in throw Offline() }) == false)
  }

  @Test("a memo this phone has discarded is not opened, though the server still has it")
  func discarded() async {
    let memo = MemoFactory.memo("m1")
    let restored = await LastPlaceRestore.conversation(
      "m1", local: { _ in nil }, fetch: { _ in memo }, isOvertaken: { false }, isDiscarded: { $0 == "m1" })
    #expect(restored == nil)
  }

  @Test("a link that arrives during the fetch wins, also once it has been taken")
  func pendingDuringFetch() async {
    let router = ConversationRouter(log: { _, _ in })
    let memo = MemoFactory.memo("m1")
    let restored = await LastPlaceRestore.conversation(
      "m1", local: { _ in nil },
      fetch: { _ in
        router.open(ConversationLink(memoID: "m2"))
        if let request = router.pending {
          _ = await router.resolve(
            request, isConfigured: true, local: { _ in MemoFactory.memo("m2") }, fetch: { _ in memo })
        }
        return memo
      }, isOvertaken: { router.hasRouted })
    #expect(router.pending == nil)
    #expect(restored == nil)
  }
}

@MainActor
@Suite("ConversationPresence after a restore")
struct RestoredPresenceTests {
  @Test("a restored conversation is untouched until the owner touches it")
  func untouched() {
    let presence = ConversationPresence()
    presence.restore("a")
    presence.show(anchorID: "a", threadID: "t1", memoIDs: ["a"])
    #expect(TakeThreadBinding.threadID(for: .hermes, presence: presence.current) == nil)
    presence.touch()
    #expect(TakeThreadBinding.threadID(for: .hermes, presence: presence.current) == "t1")
  }
}
