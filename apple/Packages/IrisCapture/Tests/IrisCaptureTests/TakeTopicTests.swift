import Foundation
import Testing

@testable import IrisCapture

/// The topic a take is filed in: asked for at the start, kept with the queue item through a crash, and sent with `create`.
struct TakeTopicTests {
  @Test func aTakeStartedInATopicCreatesItsMemoWithTheTopic() async throws {
    let directory = try temporaryDirectory()
    let harness = try await OutboxHarness(record: OutboxRecord())
    let fake = FakeCapture(directory: directory, clock: harness.clock)
    let session = CaptureSession(
      session: fake.session, routes: fake.routes, recorder: fake.recorder, outbox: harness.outbox, clock: harness.clock)

    _ = try await session.start(TakeRequest(mode: "hermes", title: "Voice memo", topicID: "topic-1"))
    await fake.record(seconds: 12)
    for _ in 0..<200 {
      guard await harness.outbox.settledInTime() else { break }
      if await harness.uploader.created.count == 1 { break }
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(await harness.uploader.created.first?.topicID == "topic-1")
    #expect(await harness.outbox.items().first?.topicID == "topic-1")
    await session.shutdown()
    await harness.outbox.shutdown()
    try? FileManager.default.removeItem(at: directory)
  }

  @Test func aQueueItemKeepsItsTopicAcrossTheRecordAndReadsOldRecordsWithoutOne() throws {
    let item = OutboxItem(
      memoID: MemoID(), kind: .text("hallo"), mode: "hermes", startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      queuedAt: Date(timeIntervalSince1970: 1_800_000_001), title: "hallo", topicID: "topic-1")
    let data = try JSONEncoder().encode(item)
    #expect(try JSONDecoder().decode(OutboxItem.self, from: data).topicID == "topic-1")

    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["topicID"] = nil
    let old = try JSONSerialization.data(withJSONObject: object)
    #expect(try JSONDecoder().decode(OutboxItem.self, from: old).topicID == nil)
  }
}
