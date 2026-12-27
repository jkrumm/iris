import Foundation
import Testing

@testable import IrisCapture

/// A store that holds the save which records a create as handed out, so a test can look at the world before that save
/// lands (and "kill" the app there).
private actor DispatchGatedStore: OutboxStore {
  private var record = OutboxRecord()
  private(set) var heldRecord: OutboxRecord?
  private var held: CheckedContinuation<Void, Never>?
  private var isOpen = false

  func load() -> OutboxRecord { record }

  func save(_ record: OutboxRecord) async {
    self.record = record
    guard !isOpen, record.items.contains(where: { $0.create == .uploading }) else { return }
    heldRecord = record
    await withCheckedContinuation { held = $0 }
  }

  func open() {
    isOpen = true
    held?.resume()
    held = nil
  }
}

struct OutboxDispatchSaveTests {
  @Test func aCreateIsSentOnlyAfterTheSaveThatMarksItLanded() async throws {
    let store = DispatchGatedStore()
    let uploader = TestUploader()
    let outbox = try await Outbox(
      store: store, uploader: uploader, clock: ManualClock(), policy: OutboxPolicy(jitter: { 0 }))
    let id = memo(1)
    try await outbox.enqueueItem(voiceItem(id))
    let enqueueing = Task { await outbox.enqueue(segment(id, 0)) }
    try #require(await waitUntil { await store.heldRecord != nil })
    try await Task.sleep(for: .milliseconds(100))  // long enough for a request that was wrongly started to show

    #expect(await uploader.createAttempts == 0, "nothing is on the wire while the dispatch is unsaved")
    let onDisk = try #require(await store.heldRecord)
    #expect(onDisk.items.first?.createMayHaveLanded == true)

    await store.open()
    try await inTime { await enqueueing.value }
    await outbox.settledInTime()
    #expect(await uploader.created.map(\.memoID) == [id], "released, it goes out")
    await outbox.shutdown()
  }

  @Test func aKillBeforeTheDispatchSaveLandedStillLeavesTheFlagForADiscard() async throws {
    let store = DispatchGatedStore()
    let outbox = try await Outbox(
      store: store, uploader: TestUploader(), clock: ManualClock(), policy: OutboxPolicy(jitter: { 0 }))
    let id = memo(1)
    try await outbox.enqueueItem(voiceItem(id))
    let enqueueing = Task { await outbox.enqueue(segment(id, 0)) }
    try #require(await waitUntil { await store.heldRecord != nil })
    let onDisk = try #require(await store.heldRecord)  // the app is killed with the save in flight

    let relaunched = try await OutboxHarness(record: onDisk)
    await relaunched.outbox.discard(id)
    await relaunched.outbox.settledInTime()
    #expect(await relaunched.uploader.deleted == [id], "the memo the server may have is deleted")

    await store.open()
    try await inTime { await enqueueing.value }
    await outbox.shutdown()
    await relaunched.outbox.shutdown()
  }

  @Test func aDiscardDuringTheDispatchSaveStopsTheCreate() async throws {
    let store = DispatchGatedStore()
    let uploader = TestUploader()
    let outbox = try await Outbox(
      store: store, uploader: uploader, clock: ManualClock(), policy: OutboxPolicy(jitter: { 0 }))
    let id = memo(1)
    try await outbox.enqueueItem(voiceItem(id))
    let enqueueing = Task { await outbox.enqueue(segment(id, 0)) }
    try #require(await waitUntil { await store.heldRecord != nil })
    let discarding = Task { await outbox.discard(id) }
    try await Task.sleep(for: .milliseconds(50))  // the discard has reached the outbox

    await store.open()
    try await inTime { await enqueueing.value }
    try await inTime { await discarding.value }
    await outbox.settledInTime()

    #expect(await uploader.created.isEmpty, "a create for a discarded take must not follow its DELETE")
    #expect(await uploader.createAttempts == 0)
    await outbox.shutdown()
  }

  @Test func theConcurrencyCapHoldsWhileADispatchIsBeingSaved() async throws {
    let harness = try await OutboxHarness(policy: OutboxPolicy(maxConcurrentUploads: 2, jitter: { 0 }))
    await harness.uploader.hold()
    let id = memo(1)
    try await harness.outbox.enqueueItem(voiceItem(id))
    for index in 0..<6 { await harness.outbox.enqueue(segment(id, index)) }
    try #require(await waitUntil { await harness.uploader.started >= 2 })
    try await Task.sleep(for: .milliseconds(50))
    #expect(await harness.uploader.maxInFlight <= 2)
    await harness.uploader.releaseAll()
    await harness.outbox.settledInTime()
    await harness.outbox.shutdown()
  }
}

/// Refuses every save that carries a transfer as handed out while `failing`: a full disk at the worst moment.
private actor FailingDispatchStore: OutboxStore {
  struct DiskFull: Error {}

  private var record = OutboxRecord()
  var failing = true
  private(set) var refused = 0

  func load() -> OutboxRecord { record }

  func save(_ record: OutboxRecord) throws {
    let handedOut =
      record.items.contains { $0.create == .uploading } || record.entries.contains { $0.state == .uploading }
      || record.memos.contains { $0.completion == .uploading }
    if failing, handedOut {
      refused += 1
      throw DiskFull()
    }
    self.record = record
  }

  func recover() { failing = false }
}

struct OutboxFailedDispatchSaveTests {
  @Test func aFailedDispatchSaveSendsNothingAndTheNextDispatchRetries() async throws {
    let store = FailingDispatchStore()
    let uploader = TestUploader()
    let clock = ManualClock()
    let outbox = try await Outbox(
      store: store, uploader: uploader, clock: clock, policy: OutboxPolicy(jitter: { 0 }))
    let id = memo(1)
    try await outbox.enqueueItem(voiceItem(id))

    await outbox.enqueue(segment(id, 0))  // dispatches the create; its save is refused
    try await Task.sleep(for: .milliseconds(100))

    #expect(await store.refused >= 1)
    #expect(await uploader.createAttempts == 0, "nothing goes out on a state the disk does not have")
    let item = try #require(await outbox.items().first)
    #expect(item.create == .pending && !item.createMayHaveLanded, "reverted to what it was before the dispatch")
    #expect(await outbox.saveFailure() != nil)

    await store.recover()
    await clock.advance(by: 3)  // the save's retry timer
    await outbox.settledInTime()
    #expect(await uploader.created.map(\.memoID) == [id], "the next dispatch sent it")
    #expect(await outbox.saveFailure() == nil)
    await outbox.shutdown()
  }

  @Test func aRevertedCreateKeepsAFlagThatWasAlreadySet() async throws {
    var item = voiceItem(memo(1))
    item.create = .failed(retryAt: Date(timeIntervalSince1970: 1_000_000))
    item.attempts = 1
    item.createMayHaveLanded = true
    var machine = OutboxStateMachine(
      record: OutboxRecord(
        entries: [OutboxEntry(segment: segment(memo(1), 0), sequence: 0, state: .pending, attempts: 0)],
        items: [item], nextSequence: 1))

    let work = machine.dispatch(now: Date(timeIntervalSince1970: 2_000_000), inFlight: 0)
    #expect(work.count == 1)
    machine.revertDispatch(work)

    let reverted = try #require(machine.items[memo(1)])
    #expect(reverted.create == .pending)
    #expect(reverted.createMayHaveLanded, "an earlier attempt may have landed; the revert does not forget it")
  }
}
