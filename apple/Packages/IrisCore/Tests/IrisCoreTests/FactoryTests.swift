import Foundation
import Testing

@testable import IrisCore

private let memoID = "7f3a1c2e-5b8d-4e61-9a0f-2c4d6e8a1b3c"
private let base = URL(fileURLWithPath: "/factory")
private let then = Date(timeIntervalSince1970: 1_800_000_000)

/// Answers what the test says, and remembers what was sent.
@MainActor
final class FakeFactory: FactoryAPI {
  var failure: FactoryError?
  private(set) var sent: [(text: String, id: String, target: FactoryTarget)] = []

  func chats() async throws(FactoryError) -> FactoryChats {
    FactoryChats(threads: [FactoryChat(thread: 1, title: "A")], on: [])
  }

  func markRead(chat: Int, upTo message: Int) async throws(FactoryError) {
    if let failure { throw failure }
  }

  func send(_ text: String, id: String, to target: FactoryTarget) async throws(FactoryError) -> Int {
    if let failure { throw failure }
    sent.append((text, id, target))
    if case .chat(let chat) = target { return chat }
    return 40
  }
}

@MainActor
private final class World {
  let factory = FakeFactory()
  let store: any FactorySendStore
  var memo: Memo?
  var time = then

  init(store: any FactorySendStore = InMemoryFactorySendStore()) {
    self.store = store
  }

  func sends() -> FactorySends {
    let time = time
    return FactorySends(
      store: store, address: { base },
      // Strong: a kick leaves a task that asks for the memo after the test has returned.
      memo: { _ in
        guard let memo = self.memo else { throw APIError.unexpectedStatus(404) }
        return memo
      },
      client: { [factory] _ in factory },
      now: { time })
  }
}

private func transcribed(_ transcript: String?) -> Memo {
  ConversationFixtures.memo(
    memoID, state: transcript == nil ? .received : .transcribed, transcript: transcript, mode: .transcribe)
}

@Suite("Factory chats")
struct FactoryTests {
  @Test(
    "record link: each form of the address",
    arguments: [
      ("iris://record?to=factory&chat=12", FactoryTarget.chat(12)),
      ("iris://record?to=factory&product=argo", FactoryTarget.newChat(product: "argo")),
      ("iris://record?to=factory", FactoryTarget.newChat(product: nil)),
      ("iris://record?chat=3&product=argo&to=factory", FactoryTarget.chat(3)),
    ])
  func link(address: String, target: FactoryTarget) throws {
    let url = try #require(URL(string: address))
    #expect(FactoryRecordLink(url: url)?.target == target)
    #expect(ConversationLink(url: url) == nil)
  }

  @Test(
    "record link: an address it cannot read records nothing",
    arguments: [
      "iris://record", "iris://record?to=hermes", "iris://record?to=factory&chat=x", "iris://record?to=factory&chat=0",
      "iris://record?to=factory&chat", "iris://record?to=factory&product=", "iris://record?to=factory&product=a%20b",
      "iris://memo/abc?to=factory", "https://record?to=factory",
    ])
  func refused(address: String) throws {
    #expect(FactoryRecordLink(url: try #require(URL(string: address))) == nil)
  }

  @Test("the open chats come newest first, one without a time last")
  func newestFirst() throws {
    let json = """
      {"threads":[{"thread":1,"title":"none"},{"thread":2,"title":"old","since":"2026-01-01T08:00:00.000Z"},
      {"thread":3,"title":"ended","since":"2026-03-01T08:00:00.000Z","endedAt":"2026-03-02T08:00:00.000Z"},
      {"thread":4,"title":"new","since":"2026-02-01T08:00:00.000Z"}],"on":[]}
      """
    let chats = try JSONDecoder().decode(FactoryChats.self, from: Data(json.utf8))
    #expect(chats.open.map(\.thread) == [4, 2, 1])
  }

  @Test("the words go to the chat once the transcript is there, under the memo's id")
  @MainActor
  func sendsTranscript() async {
    let world = World()
    let sends = world.sends()
    sends.expect(memoID: memoID, target: .chat(12))

    await sends.flush()
    world.memo = transcribed(nil)
    await sends.flush()
    #expect(world.factory.sent.isEmpty)

    world.memo = transcribed("Bitte prüfen.")
    await sends.flush()
    await sends.flush()
    #expect(world.factory.sent.map(\.text) == ["Bitte prüfen."])
    #expect(world.factory.sent.map(\.id) == [memoID])
    #expect(sends.send(of: memoID)?.state == .sent(chat: 12))
    #expect(sends.send(of: memoID).flatMap { sends.chatURL(of: $0) }?.path == "/factory/chats/12")
  }

  @Test("the factory away keeps the words, also over a restart, and sends them when it is back")
  @MainActor
  func awayAndBack() async {
    let world = World()
    world.factory.failure = .away
    let first = world.sends()
    first.expect(memoID: memoID, target: .newChat(product: "argo"), text: "Hallo")
    await first.flush()
    #expect(first.send(of: memoID)?.state == .kept)

    world.factory.failure = nil
    let second = world.sends()
    await second.flush()
    #expect(second.send(of: memoID)?.state == .sent(chat: 40))
    #expect(world.factory.sent.map(\.id) == [memoID])
  }

  @Test("a send of 8 days is not tried again, stays listed as expired and goes out once a chat is picked")
  @MainActor
  func expired() async {
    let world = World()
    world.factory.failure = .away
    let first = world.sends()
    first.expect(memoID: memoID, target: .chat(12), text: "Hallo")
    await first.flush()

    world.factory.failure = nil
    world.time = then.addingTimeInterval(8 * 24 * 60 * 60)
    let later = world.sends()
    await later.flush()
    #expect(later.send(of: memoID)?.state == .expired)
    #expect(world.factory.sent.isEmpty)
    let reopened = world.sends()
    #expect(reopened.send(of: memoID)?.state == .expired)

    reopened.expect(memoID: memoID, target: .chat(1))
    await reopened.flush()
    #expect(reopened.send(of: memoID)?.state == .sent(chat: 1))
    #expect(world.factory.sent.map(\.text) == ["Hallo"])
  }

  @Test("sends that do not decode are set aside by the next save, not written over")
  @MainActor
  func garbage() throws {
    let folder = try TemporaryFolder()
    let url = folder.file("factory-sends.json")
    let garbage = Data("{ not json".utf8)
    try garbage.write(to: url)
    let sends = World(store: FileFactorySendStore(fileURL: url)).sends()
    sends.expect(memoID: memoID, target: .chat(1), text: "Hallo")
    let aside = try #require(try folder.quarantined().first)
    #expect(try Data(contentsOf: folder.file(aside)) == garbage)
    #expect(try FileFactorySendStore(fileURL: url).load().map(\.memoID) == [memoID])
  }

  @Test("a send that cannot be saved is kept in memory and says so; the next kick saves it")
  @MainActor
  func unsaved() throws {
    let folder = try TemporaryFolder()
    let store = FileFactorySendStore(fileURL: folder.file("factory-sends.json"))
    let sends = World(store: store).sends()
    try folder.setMode(0o500)
    sends.expect(memoID: memoID, target: .chat(1), text: "Hallo")
    #expect(sends.send(of: memoID)?.state == .waiting && sends.isUnsaved(memoID))

    try folder.setMode(0o700)
    sends.kick()
    #expect(!sends.isUnsaved(memoID))
    #expect(try store.load().map(\.memoID) == [memoID])
  }

  @Test("while the file cannot be read nothing is written; then its sends and what came since are merged")
  @MainActor
  func unreadable() throws {
    let folder = try TemporaryFolder()
    let url = folder.file("factory-sends.json")
    let store = FileFactorySendStore(fileURL: url)
    func stored(_ id: String, _ state: FactorySend.State) -> FactorySend {
      FactorySend(memoID: id, target: .chat(1), text: "old", since: then, state: state)
    }
    try store.save([stored("sent", .sent(chat: 1)), stored("waiting", .refused("no")), stored("gone", .kept)])
    let before = try Data(contentsOf: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)

    let sends = World(store: store).sends()
    sends.expect(memoID: "sent", target: .chat(2))
    sends.expect(memoID: "waiting", target: .chat(2))
    sends.expect(memoID: "new", target: .chat(2))
    sends.forget(memoID: "gone")
    #expect(sends.isUnsaved("new"))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    #expect(try Data(contentsOf: url) == before)

    sends.kick()
    #expect(sends.send(of: "sent")?.state == .sent(chat: 1))
    #expect(sends.send(of: "waiting")?.target == .chat(2) && sends.send(of: "waiting")?.text == "old")
    #expect(sends.send(of: "gone") == nil && !sends.isUnsaved("new"))
    #expect(try store.load().map(\.memoID).sorted() == ["new", "sent", "waiting"])
  }

  @Test("an unknown chat is said in the factory's words and not retried, until another chat is picked")
  @MainActor
  func unknownChat() async {
    let world = World()
    world.factory.failure = .refused("no chat 99")
    let sends = world.sends()
    sends.expect(memoID: memoID, target: .chat(99), text: "Hallo")
    await sends.flush()
    #expect(sends.send(of: memoID)?.state == .refused("no chat 99"))

    world.factory.failure = nil
    await sends.flush()
    #expect(world.factory.sent.isEmpty)

    sends.expect(memoID: memoID, target: .chat(1))
    await sends.flush()
    #expect(sends.send(of: memoID)?.state == .sent(chat: 1))

    sends.expect(memoID: memoID, target: .chat(2))
    await sends.flush()
    #expect(world.factory.sent.count == 1)
  }

  @Test("each kick while something is pending takes a new hold on the process and ends the one before")
  @MainActor
  func keepsAwake() {
    let world = World()
    let sends = world.sends()
    var taken = 0
    var ended = 0
    sends.keepAwake = {
      taken += 1
      return { ended += 1 }
    }
    sends.expect(memoID: memoID, target: .chat(1))
    sends.kick()
    #expect(taken == 2 && ended == 1)
  }

  @Test("a memo without the address has no send, and a discarded one loses it")
  @MainActor
  func untouched() async {
    let world = World()
    world.memo = transcribed("Hallo")
    let sends = world.sends()
    await sends.flush()
    #expect(sends.send(of: memoID) == nil && world.factory.sent.isEmpty)

    sends.expect(memoID: memoID, target: .chat(1))
    sends.forget(memoID: memoID)
    await sends.flush()
    #expect(sends.send(of: memoID) == nil)
  }

  @Test("the share sheet: the words go to the picked chat, and a retry carries the same id")
  @MainActor
  func share() async {
    let factory = FakeFactory()
    factory.failure = .away
    let model = ShareModel(client: FakeAPIClient(), factory: { factory })
    await model.refreshFactory()
    model.text = "Schau dir das an"
    model.destination = .chat(1)
    await model.send()
    #expect(model.phase == .failed(.factoryAway))

    factory.failure = nil
    await model.send()
    await model.send()
    #expect(model.phase == .sent)
    #expect(factory.sent.map(\.text) == ["Schau dir das an"])
    #expect(factory.sent.map(\.target) == [.chat(1)])
  }

  @Test("the client: a message, a new chat, and what each answer means")
  func client() async throws {
    let server = StubServer { request in
      switch request.url.path {
      case "/v1/threads/12/messages": .text(200, #"{"thread":12,"n":3}"#)
      case "/v1/threads": .text(200, #"{"thread":13}"#)
      case "/v1/threads/12/read": .text(200, #"{"thread":12}"#)
      case "/v1/threads/99/messages": .text(404, #"{"error":"no chat 99","code":"not_found"}"#)
      case "/v1/threads/5/messages": .text(404, "NOT_FOUND")
      default: .empty(401)
      }
    }
    let factory = URLSessionFactoryClient(baseURL: server.baseURL(), session: server.makeSession())

    #expect(try await factory.send("a", id: memoID, to: .chat(12)) == 12)
    let message = try #require(server.request)
    #expect(message.method == "POST" && message.header("Authorization") == nil)
    #expect(message.header("Content-Type") == "application/json")

    #expect(try await factory.send("a", id: memoID, to: .newChat(product: "argo")) == 13)
    await #expect(throws: FactoryError.refused("no chat 99")) {
      try await factory.send("a", id: memoID, to: .chat(99))
    }
    await #expect(throws: FactoryError.away) { try await factory.send("a", id: memoID, to: .chat(5)) }
    await #expect(throws: FactoryError.away) { try await factory.send("a", id: memoID, to: .chat(6)) }

    try await factory.markRead(chat: 12, upTo: 5)
    #expect(server.requests.last?.method == "POST" && server.requests.last?.url.path == "/v1/threads/12/read")
    await #expect(throws: FactoryError.away) { try await factory.markRead(chat: 6, upTo: 1) }
  }
}
