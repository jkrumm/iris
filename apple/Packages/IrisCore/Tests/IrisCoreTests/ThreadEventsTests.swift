import Foundation
import Testing

@testable import IrisCore

@Suite("Thread read mark")
struct ThreadEventsTests {
  private let threadID = "7c2e9a14-5d38-4f61-b0a7-3e8f1c6d9b42"

  @Test("thread.updated decodes to the conversation and what is unread now")
  func decodes() throws {
    let data = try #require(String(bytes: try Contracts.fixtureData("events.thread-updated"), encoding: .utf8))
    let event = try ServerEvent.decode(SSEEvent(event: "thread.updated", data: data))
    #expect(event == .threadUpdated(ThreadEvent(id: threadID, unread: 1)))
  }

  private func thread(unread: Int) -> ThreadDetail {
    let created = Date(timeIntervalSince1970: 1_000)
    return ThreadDetail(
      thread: MemoThread(
        id: threadID, kind: "hermes", title: "Report", createdAt: created, updatedAt: created, unread: unread),
      memos: [], messages: [])
  }

  @Test("the fake sets the mark: nothing unread, one event, one call")
  func fakeMarksRead() async throws {
    let fake = FakeAPIClient()
    await fake.seed(thread(unread: 2))
    var events = fake.events().makeAsyncIterator()

    let marked = try await fake.markThreadRead(id: threadID)

    #expect(marked.unread == 0)
    #expect(try await fake.thread(id: threadID).thread.unread == 0)
    #expect(try await events.next() == .threadUpdated(ThreadEvent(id: threadID, unread: 0)))
    #expect(await fake.calls.contains(.markThreadRead(id: threadID)))
  }

  @Test("another device's mark reaches the stream with no call of this client")
  func readElsewhere() async throws {
    let fake = FakeAPIClient()
    await fake.seed(thread(unread: 1))
    var events = fake.events().makeAsyncIterator()

    await fake.readElsewhere(thread: threadID)

    #expect(try await events.next() == .threadUpdated(ThreadEvent(id: threadID, unread: 0)))
    #expect(await fake.calls.isEmpty)
  }

  @Test("an unknown thread is a 404")
  func unknown() async {
    let fake = FakeAPIClient()
    await #expect(throws: APIError.self) { try await fake.markThreadRead(id: "nope") }
  }
}
