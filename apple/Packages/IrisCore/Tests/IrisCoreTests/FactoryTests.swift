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
private func factorySends(_ factory: FakeFactory, base: URL? = base, offersChats: Bool = false) -> FactorySends {
  FactorySends(address: { base }, offersChats: { offersChats }, client: { _ in factory })
}

@Suite("Factory chats")
struct FactoryTests {
  @Test(
    "record link: each form of the address",
    arguments: [
      ("iris://record?to=factory&chat=12", FactoryTarget.chat(12)),
      ("iris://record?to=factory&product=argo", FactoryTarget.newChat(product: "argo")),
      ("iris://record?to=factory", nil),
      ("iris://record?chat=3&product=argo&to=factory", FactoryTarget.chat(3)),
    ])
  func link(address: String, target: FactoryTarget?) throws {
    let url = try #require(URL(string: address))
    let link = try #require(FactoryRecordLink(url: url))
    #expect(link.target == target)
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

  @Test("a target says the wire's to; a new chat of no product cannot")
  func receiver() {
    #expect(FactoryTarget.chat(12).receiver == .chat(12))
    #expect(FactoryTarget.newChat(product: "argo").receiver == .product("argo"))
    #expect(FactoryTarget.newChat(product: nil).receiver == nil)
  }

  @Test("to reads and writes as the wire spells it")
  func wire() throws {
    for (receiver, json) in [
      (MemoReceiver.hermes, #""hermes""#), (.chat(12), #"{"chat":12}"#), (.product("argo"), #"{"product":"argo"}"#),
    ] {
      #expect(String(data: try JSONEncoder().encode(receiver), encoding: .utf8) == json)
      #expect(try JSONDecoder().decode(MemoReceiver.self, from: Data(json.utf8)) == receiver)
    }
  }

  @Test("a send goes out once, under the memo's id, and says where it went")
  @MainActor
  func sendsOnce() async {
    let factory = FakeFactory()
    let sends = factorySends(factory)
    sends.send(memoID: memoID, target: .chat(12), text: "Bitte prüfen.")
    sends.send(memoID: memoID, target: .chat(12), text: "Bitte prüfen.")
    await sends.settled(memoID: memoID)
    sends.send(memoID: memoID, target: .chat(1), text: "Noch einmal")
    await sends.settled(memoID: memoID)
    #expect(factory.sent.map(\.text) == ["Bitte prüfen."])
    #expect(factory.sent.map(\.id) == [memoID])
    #expect(sends.send(of: memoID)?.state == .sent(chat: 12))
    #expect(sends.send(of: memoID).flatMap { sends.chatURL(of: $0) }?.path == "/factory/chats/12")
  }

  @Test("a factory that is away or refuses is shown, not retried; Retry sends the same words again")
  @MainActor
  func failureAndRetry() async {
    let factory = FakeFactory()
    factory.failure = .away
    let sends = factorySends(factory)
    sends.send(memoID: memoID, target: .chat(12), text: "Hallo")
    await sends.settled(memoID: memoID)
    #expect(sends.send(of: memoID)?.state == .away)

    factory.failure = .refused("no chat 12")
    sends.retry(memoID: memoID)
    await sends.settled(memoID: memoID)
    #expect(sends.send(of: memoID)?.state == .refused("no chat 12"))

    factory.failure = nil
    sends.retry(memoID: memoID)
    await sends.settled(memoID: memoID)
    #expect(sends.send(of: memoID)?.state == .sent(chat: 12))
    #expect(factory.sent.map(\.id) == [memoID])
  }

  @Test("the queue of an earlier version: each pending entry is sent once, then the file goes")
  @MainActor
  func leftovers() async throws {
    let folder = try TemporaryFolder()
    let url = folder.file("factory-sends.json")
    let entries = """
      [{"memoID":"a","target":{"chat":{"_0":1}},"text":"known","since":0,"state":{"waiting":{}}},
       {"memoID":"b","target":{"newChat":{"product":"argo"}},"since":0,"state":{"kept":{}}},
       {"memoID":"c","target":{"chat":{"_0":1}},"text":"done","since":0,"state":{"sent":{"chat":1}}}]
      """
    try Data(entries.utf8).write(to: url)
    let factory = FakeFactory()
    let sends = factorySends(factory)
    await sends.sendLeftovers(file: url) { id in
      ConversationFixtures.memo(id, state: .transcribed, transcript: "transcript", mode: .transcribe)
    }
    #expect(factory.sent.map(\.text) == ["known", "transcript"])
    #expect(factory.sent.map(\.target) == [.chat(1), .newChat(product: "argo")])
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test("what the old queue cannot send yet stays for the next launch: no address, no server, no transcript")
  @MainActor
  func leftoversKept() async throws {
    let folder = try TemporaryFolder()
    let url = folder.file("factory-sends.json")
    let since = Date().timeIntervalSinceReferenceDate
    let entries = """
      [{"memoID":"outbox","target":{"chat":{"_0":1}},"since":\(since),"state":{"waiting":{}}},
       {"memoID":"transcribing","target":{"chat":{"_0":1}},"since":\(since),"state":{"waiting":{}}},
       {"memoID":"words","target":{"chat":{"_0":1}},"text":"t","since":\(since),"state":{"kept":{}}},
       {"memoID":"old","target":{"chat":{"_0":1}},"since":0,"state":{"waiting":{}}}]
      """
    try Data(entries.utf8).write(to: url)
    let factory = FakeFactory()
    @MainActor func memo(_ id: String) throws -> Memo {
      if id == "transcribing" {
        return ConversationFixtures.memo(id, state: .received, transcript: nil, mode: .transcribe)
      }
      throw APIError.server(status: 404, body: ErrorBody(error: .notFound, message: "no memo"))
    }
    await factorySends(factory, base: nil).sendLeftovers(file: url) { try memo($0) }
    #expect(factory.sent.isEmpty)

    await factorySends(factory).sendLeftovers(file: url) { try memo($0) }
    #expect(factory.sent.map(\.id) == ["words"])

    // The next launch reads only what is left, and the file goes with the last of it.
    await factorySends(factory).sendLeftovers(file: url) { id in
      ConversationFixtures.memo(id, state: .transcribed, transcript: "late", mode: .transcribe)
    }
    #expect(factory.sent.map(\.id) == ["words", "outbox", "transcribing"])
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test("a discarded memo loses its send")
  @MainActor
  func forgotten() async {
    let sends = factorySends(FakeFactory())
    sends.send(memoID: memoID, target: .chat(1), text: "Hallo")
    sends.forget(memoID: memoID)
    await sends.settled(memoID: memoID)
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

  @Test("a message that cannot be encoded is refused, and nothing is sent")
  func unencodableMessage() async {
    struct Unencodable: LocalizedError {
      var errorDescription: String? { "cannot be encoded" }
    }
    let server = StubServer { _ in .empty(401) }
    let factory = URLSessionFactoryClient(
      baseURL: server.baseURL(), session: server.makeSession(), encode: { _ in throw Unencodable() })

    await #expect(throws: FactoryError.refused("cannot be encoded")) {
      try await factory.send("a", id: "memo", to: .chat(12))
    }
    await #expect(throws: FactoryError.refused("cannot be encoded")) { try await factory.markRead(chat: 12, upTo: 5) }
    #expect(server.requests.isEmpty)
  }
}
