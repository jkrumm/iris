import Foundation
import Testing

@testable import IrisCapture

/// A queue file written before `completeMayHaveLanded` has no flag. Reading its absence as "never sent" let a tail grow a memo
/// whose `complete` had reached the server; nothing in such a record proves it had not.
struct LegacyMemoRecordTests {
  /// What an older build wrote: the memo without the flag.
  private func legacyDecoded(_ completion: OutboxState, attempts: Int) throws -> OutboxMemo {
    let current = OutboxMemo(memoID: memo(1), segmentCount: 2, completion: completion, attempts: attempts)
    var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
    #expect(object["completeMayHaveLanded"] != nil, "the current build always writes the flag")
    object["completeMayHaveLanded"] = nil
    return try JSONDecoder().decode(OutboxMemo.self, from: JSONSerialization.data(withJSONObject: object))
  }

  /// A build with topics stored the topic of a queued take and of a typed memo beside the item.
  @Test(arguments: [voiceItem(memo(1)), textItem(memo(2))])
  func anItemQueuedWithATopicStillDecodesAndUploads(item: OutboxItem) async throws {
    var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
    object["topicID"] = "topic-japan"
    let stored = try JSONDecoder().decode(OutboxItem.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(stored == item)
    let harness = try await OutboxHarness(record: OutboxRecord(items: [stored]))

    // A take is created once it has a first segment; a typed memo goes out alone.
    if item.kind == .voice { await harness.outbox.enqueue(segment(item.memoID, 0)) }
    await harness.outbox.resume()
    await harness.outbox.settledInTime()

    #expect(await harness.uploader.created.map(\.memoID) == [item.memoID])
    await harness.outbox.shutdown()
  }

  /// "Retry now" resets a memo's attempts to 0 and its completion to pending, so a pending completion with no attempts is
  /// also what a `complete` that went out and was refused leaves behind: no state of a legacy record proves it was not sent.
  @Test(arguments: [
    (OutboxState.pending, 0), (.pending, 3), (.uploading, 0), (.failed(retryAt: Date(timeIntervalSince1970: 5)), 1),
    (.stalled, 10), (.uploaded, 0),
  ])
  func aRecordWithoutTheFlagMayHaveLanded(completion: OutboxState, attempts: Int) throws {
    #expect(try legacyDecoded(completion, attempts: attempts).completeMayHaveLanded == true)
  }

  @Test func theFlagItselfRoundTrips() throws {
    var current = OutboxMemo(memoID: memo(1), segmentCount: 2, completion: .pending, attempts: 0)
    #expect(
      try JSONDecoder().decode(OutboxMemo.self, from: JSONEncoder().encode(current)).completeMayHaveLanded == false)
    current.completeMayHaveLanded = true
    #expect(
      try JSONDecoder().decode(OutboxMemo.self, from: JSONEncoder().encode(current)).completeMayHaveLanded == true)
  }

  @Test func aTailOfALegacyMemoWithAFailedCompleteIsSetAsideNotGrownInto() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let id = memo(1)
    var item = voiceItem(id)
    item.create = .uploaded
    item.createMayHaveLanded = true
    let present = (0..<2).map { directory.appending(path: "\(id.uuidString)-\($0).m4a") }
    for url in present { try Data("audio".utf8).write(to: url) }
    let tail = directory.appending(path: "\(id.uuidString)-2.m4a")
    try Data("audio".utf8).write(to: tail)
    let entries = present.enumerated().map { index, url in
      OutboxEntry(
        segment: ClosedSegment(memoID: id, index: index, fileURL: url, byteCount: 5, duration: 10), sequence: index,
        state: .uploaded, attempts: 0)
    }
    let legacy = try legacyDecoded(.failed(retryAt: Date(timeIntervalSince1970: 5)), attempts: 1)
    let harness = try await OutboxHarness(
      record: OutboxRecord(entries: entries, memos: [legacy], items: [item], nextSequence: 2))

    let report = await harness.outbox.sweepOrphans(
      using: DirectorySegmentFiles(directory: directory, inspect: { _ in (5, 10) }))

    #expect(report.adopted.isEmpty && report.quarantined.count == 1, "the server may hold the memo closed at two")
    #expect(await harness.outbox.memos().first?.segmentCount == 2)
    await harness.outbox.shutdown()
  }

  /// A queue with a legacy memo, its files on disk and a tail file beside them.
  private func sweepWithLegacyMemo(create: OutboxState, segments: OutboxState) async throws -> (SweepReport, Int?) {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let id = memo(1)
    var item = voiceItem(id)
    item.create = create
    let present = (0..<2).map { directory.appending(path: "\(id.uuidString)-\($0).m4a") }
    for url in present { try Data("audio".utf8).write(to: url) }
    try Data("audio".utf8).write(to: directory.appending(path: "\(id.uuidString)-2.m4a"))
    let entries = present.enumerated().map { index, url in
      OutboxEntry(
        segment: ClosedSegment(memoID: id, index: index, fileURL: url, byteCount: 5, duration: 10), sequence: index,
        state: segments, attempts: 0)
    }
    let legacy = try legacyDecoded(.pending, attempts: 0)
    let harness = try await OutboxHarness(
      record: OutboxRecord(entries: entries, memos: [legacy], items: [item], nextSequence: 2))
    let report = await harness.outbox.sweepOrphans(
      using: DirectorySegmentFiles(directory: directory, inspect: { _ in (5, 10) }))
    let count = await harness.outbox.memos().first?.segmentCount
    await harness.outbox.shutdown()
    return (report, count)
  }

  @Test func aTailOfALegacyMemoWhoseCreateIsStillPendingJoinsIt() async throws {
    let (report, count) = try await sweepWithLegacyMemo(create: .pending, segments: .pending)
    #expect(report.adopted.count == 1 && report.quarantined.isEmpty, "complete cannot have gone out before the create")
    #expect(count == 3)
  }

  @Test func aTailOfALegacyMemoWithASegmentNotYetUploadedJoinsIt() async throws {
    let (report, count) = try await sweepWithLegacyMemo(create: .uploaded, segments: .pending)
    #expect(report.adopted.count == 1 && report.quarantined.isEmpty, "complete waits for every segment")
    #expect(count == 3)
  }

  @Test func aTailOfALegacyMemoWithEverythingUploadedStaysOutBecauseCompleteMayHaveGone() async throws {
    let (report, count) = try await sweepWithLegacyMemo(create: .uploaded, segments: .uploaded)
    #expect(report.adopted.isEmpty && report.quarantined.count == 1)
    #expect(count == 2)
  }
}
