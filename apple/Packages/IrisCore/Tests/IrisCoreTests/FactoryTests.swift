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
  let store = InMemoryFactorySendStore()
  var memo: Memo?

  func sends() -> FactorySends {
    FactorySends(
      store: store, address: { base },
      // Strong: a kick leaves a task that asks for the memo after the test has returned.
      memo: { _ in
        guard let memo = self.memo else { throw APIError.unexpectedStatus(404) }
        return memo
      },
      client: { [factory] _ in factory },
      now: { then })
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
  }
}
