import Foundation
import IrisCapture
import IrisCore
import Testing

@testable import Iris

@Suite("Topic on create")
struct TopicUploadTests {
  private func item(topicID: String?) -> OutboxItem {
    OutboxItem(
      memoID: MemoID(), kind: .text("Hallo"), mode: "hermes", startedAt: MemoFactory.now, queuedAt: MemoFactory.now,
      title: "Hallo", topicID: topicID)
  }

  @Test("a queued memo is created in its topic")
  func filed() async throws {
    let client = FakeAPIClient(now: { MemoFactory.now })
    let japan = try await client.createTopic(CreateTopicRequest(name: "Japan"))
    let queued = item(topicID: japan.id)

    try await APIOutboxUploader(client: client, created: CreatedMemoLog()).create(queued)

    #expect(try await client.memo(id: queued.memoID.wireID).memo.topicId == japan.id)
  }

  @Test("a topic deleted while the memo waited does not stall it: it is created unfiled")
  func topicGone() async throws {
    let client = FakeAPIClient(now: { MemoFactory.now })
    let queued = item(topicID: "deleted-meanwhile")

    try await APIOutboxUploader(client: client, created: CreatedMemoLog()).create(queued)

    let memo = try await client.memo(id: queued.memoID.wireID).memo
    #expect(memo.topicId == nil)
    #expect(memo.transcript == "Hallo")
  }
}
