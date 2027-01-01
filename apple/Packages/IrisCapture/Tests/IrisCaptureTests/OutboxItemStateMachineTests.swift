import Foundation
import Testing

@testable import IrisCapture

struct OutboxItemStateMachineTests {
  let t0 = Date(timeIntervalSince1970: 1_000_000)
  let policy = OutboxPolicy(
    maxConcurrentUploads: 2, baseDelay: 2, maxDelay: 300, jitterFraction: 0.25, maxAttempts: 3, jitter: { 0 })

  private func machine(_ record: OutboxRecord = OutboxRecord()) -> OutboxStateMachine {
    OutboxStateMachine(record: record, policy: policy)
  }

  @Test func enqueueItemIsIdempotentPerMemoId() {
    var machine = machine()
    let step1 = machine.enqueueItem(textItem(memo(1)))
    #expect(step1)
    let step2 = machine.enqueueItem(textItem(memo(1), text: "another body"))
    #expect(!step2)
    #expect(machine.items.count == 1)
  }

  @Test func aTextItemIsCreatedThenForgotten() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    let work = machine.dispatch(now: t0, inFlight: 0)
    #expect(work.count == 1)
    guard case .create(let sent) = work.first else {
      Issue.record("expected a create")
      return
    }
    #expect(sent.memoID == memo(1))
    #expect(machine.queue().first?.status == .sending)

    machine.createSucceeded(memo(1))
    #expect(machine.items.isEmpty)
    // A repeat of the same id after it went through does not queue it again.
    let step3 = machine.enqueueItem(textItem(memo(1)))
    #expect(!step3)
  }

  @Test func aVoiceItemHoldsItsSegmentsAndCompletionBackUntilItIsCreated() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.finishMemo(memo(1), segmentCount: 1)

    let first = machine.dispatch(now: t0, inFlight: 0)
    #expect(first.count == 1, "only the create goes out")
    let step4 = machine.dispatch(now: t0, inFlight: 1)
    #expect(step4.isEmpty, "nothing else of the memo moves before the create")

    machine.createSucceeded(memo(1))
    #expect(machine.items[memo(1)]?.create == .uploaded)
    let step5 = machine.dispatch(now: t0, inFlight: 0)
    #expect(step5 == [.upload(segment(memo(1), 0))])
    machine.uploadSucceeded(SegmentKey(memoID: memo(1), index: 0))
    let step6 = machine.dispatch(now: t0, inFlight: 0)
    #expect(step6 == [.complete(memo(1), segmentCount: 1)])
    machine.completeSucceeded(memo(1))
    #expect(machine.items.isEmpty)
    #expect(machine.entries.isEmpty)
  }

  @Test func aTakeIsNotCreatedBeforeItHasASegmentOrEnded() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    #expect(machine.dispatch(now: t0, inFlight: 0).isEmpty, "a take that may still be cancelled stays off the server")

    machine.enqueue(segment(memo(1), 0))
    let withSegment = machine.dispatch(now: t0, inFlight: 0)
    #expect(withSegment.count == 1)

    var ended = self.machine()
    ended.enqueueItem(voiceItem(memo(2)))
    ended.finishMemo(memo(2), segmentCount: 1)
    #expect(ended.dispatch(now: t0, inFlight: 0).count == 1)
  }

  @Test func aFailedCreateBacksOffWithTheJitterFreeSchedule() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, reason: "offline")

    #expect(machine.items[memo(1)]?.create == .failed(retryAt: t0.addingTimeInterval(2)))
    #expect(machine.nextWake(after: t0) == t0.addingTimeInterval(2))
    let step7 = machine.dispatch(now: t0.addingTimeInterval(1), inFlight: 0)
    #expect(step7.isEmpty)
    let step8 = machine.dispatch(now: t0.addingTimeInterval(2), inFlight: 0)
    #expect(step8.count == 1)
    #expect(machine.queue().first?.status == .sending)
  }

  @Test func theQueueReportsTheRetryAndTheReasonOfAFailure() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, reason: "offline")
    #expect(machine.queue().first?.status == .failed(retryAt: t0.addingTimeInterval(2), reason: "offline"))
  }

  @Test func afterMaxAttemptsTheItemStallsAndNothingIsScheduled() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    var now = t0
    for _ in 0..<3 {
      let work = machine.dispatch(now: now, inFlight: 0)
      #expect(work.count == 1)
      machine.createFailed(memo(1), now: now)
      now = now.addingTimeInterval(1_000)
    }
    #expect(machine.items[memo(1)]?.create == .stalled)
    #expect(machine.nextWake(after: t0) == nil)
    let step9 = machine.dispatch(now: now, inFlight: 0)
    #expect(step9.isEmpty)
    #expect(machine.queue().first?.status == .failed(retryAt: nil, reason: nil))
  }

  @Test func transientFailuresNeverStallHoweverLongTheyLast() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    var now = t0
    for _ in 0..<30 {
      let work = machine.dispatch(now: now, inFlight: 0)
      #expect(work.count == 1)
      machine.createFailed(memo(1), now: now, transient: true, reason: "offline")
      now = now.addingTimeInterval(1_000)
    }
    guard case .failed(let retryAt)? = machine.items[memo(1)]?.create else {
      Issue.record("expected a backoff, got \(String(describing: machine.items[memo(1)]?.create))")
      return
    }
    #expect(retryAt <= now.addingTimeInterval(-1_000 + 300 * 1.25), "the delay stays capped")
    let next = machine.dispatch(now: now, inFlight: 0)
    #expect(next.count == 1, "and the next attempt still comes")
  }

  @Test func aRefusalAfterAStretchOfTransientFailuresStillStalls() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    var now = t0
    for _ in 0..<2 {
      _ = machine.dispatch(now: now, inFlight: 0)
      machine.createFailed(memo(1), now: now, transient: true)
      now = now.addingTimeInterval(1_000)
    }
    _ = machine.dispatch(now: now, inFlight: 0)
    machine.createFailed(memo(1), now: now)
    #expect(machine.items[memo(1)]?.create == .stalled)
  }

  @Test func retryBackedOffMakesWaitingTransfersDueAndLeavesStalledOnesAlone() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueItem(textItem(memo(2), queuedAt: t0.addingTimeInterval(1)))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, transient: true)
    machine.createFailed(memo(2), now: t0, permanent: true, reason: "refused")
    let early = machine.dispatch(now: t0, inFlight: 0)
    #expect(early.isEmpty, "memo 1 is waiting out its backoff")

    let changed = machine.retryBackedOff()
    #expect(changed)
    let work = machine.dispatch(now: t0, inFlight: 0)
    #expect(work.count == 1)
    guard case .create(let item)? = work.first else {
      Issue.record("expected the create of memo 1")
      return
    }
    #expect(item.memoID == memo(1))
    #expect(item.attempts == 1, "the attempt count, and with it the next delay, is kept")
    #expect(machine.items[memo(2)]?.create == .stalled)
    let again = machine.retryBackedOff()
    #expect(!again, "nothing is left waiting")
  }

  @Test func aSavedConnectionRetriesOnlyWhatARefusedTokenStalled() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueItem(textItem(memo(2), queuedAt: t0.addingTimeInterval(1)))
    _ = machine.dispatch(now: t0, inFlight: 0)
    for _ in 0..<policy.maxAttempts { machine.createFailed(memo(1), now: t0, refusedToken: true) }
    machine.createFailed(memo(2), now: t0, permanent: true, reason: "refused")
    #expect(machine.items[memo(1)]?.create == .stalled)

    // The mark survives the saved queue.
    var reloaded = self.machine(machine.record)
    let changed = reloaded.retryRefusedToken()
    #expect(changed)
    #expect(reloaded.items[memo(1)]?.create == .pending)
    #expect(reloaded.items[memo(1)]?.attempts == 0)
    #expect(reloaded.items[memo(2)]?.create == .stalled)
    let again = reloaded.retryRefusedToken()
    #expect(!again)
  }

  @Test func anItemWithAnotherStallWaitsForTheUser() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.enqueue(segment(memo(1), 1))
    machine.createSucceeded(memo(1))
    machine.uploadFailed(SegmentKey(memoID: memo(1), index: 0), now: t0, permanent: true)
    for _ in 0..<policy.maxAttempts {
      machine.uploadFailed(SegmentKey(memoID: memo(1), index: 1), now: t0, refusedToken: true)
    }
    let changed = machine.retryRefusedToken()
    #expect(!changed)
  }

  @Test func aSavedConnectionRetriesADeleteARefusedTokenStalled() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.discard(memo(1), deleteOnServer: true)
    machine.releaseDeletion(memo(1))
    for _ in 0..<policy.maxAttempts { machine.deleteFailed(memo(1), now: t0, refusedToken: true) }
    #expect(machine.deletions[memo(1)]?.state == .stalled)

    var reloaded = self.machine(machine.record)
    let changed = reloaded.retryRefusedToken()
    #expect(changed)
    #expect(reloaded.deletions[memo(1)]?.state == .pending)
  }

  @Test func aTakeStillRecordingIsNeverReportedAsFailed() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, permanent: true, reason: "refused")
    #expect(machine.queue().first?.status == .recording, "Settings must not offer Discard on a live take")

    var backingOff = self.machine()
    backingOff.enqueueItem(voiceItem(memo(2)))
    backingOff.enqueue(segment(memo(2), 0))
    _ = backingOff.dispatch(now: t0, inFlight: 0)
    backingOff.createFailed(memo(2), now: t0, transient: true)
    #expect(backingOff.queue().first?.status == .recording)

    backingOff.finishMemo(memo(2), segmentCount: 1)
    guard case .failed(let retryAt?, _)? = backingOff.queue().first?.status else {
      Issue.record("once the take is over the failure shows")
      return
    }
    #expect(retryAt > t0)
  }

  @Test func aPermanentRefusalStallsAtOnce() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, permanent: true, reason: "thread is gone")
    #expect(machine.items[memo(1)]?.create == .stalled)
    #expect(machine.items[memo(1)]?.lastError == "thread is gone")
  }

  @Test func retryNowReArmsAStalledItemWithAFreshAttemptCount() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, permanent: true, reason: "refused")

    let r10 = machine.retryNow(memo(1))
    #expect(r10)
    #expect(machine.items[memo(1)]?.create == .pending)
    #expect(machine.items[memo(1)]?.attempts == 0)
    #expect(machine.items[memo(1)]?.lastError == nil)
    let r11 = machine.dispatch(now: t0, inFlight: 0)
    #expect(r11.count == 1)
    let r12 = machine.retryNow(memo(1))
    #expect(!r12, "an item that is in flight has nothing to retry")
  }

  @Test func retryNowAlsoReArmsAStalledSegmentAndCompletion() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.finishMemo(memo(1), segmentCount: 1)
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createSucceeded(memo(1))
    _ = machine.dispatch(now: t0, inFlight: 0)
    let key = SegmentKey(memoID: memo(1), index: 0)
    machine.uploadFailed(key, now: t0, permanent: true, reason: "too large")
    #expect(machine.queue().first?.status == .failed(retryAt: nil, reason: "too large"))

    let r13 = machine.retryNow(memo(1))
    #expect(r13)
    #expect(machine.entries[key]?.state == .pending)
    #expect(machine.queue().first?.status == .waiting)
  }

  @Test func discardForgetsEverythingAndRefusesLateSegments() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.enqueue(segment(memo(1), 1))
    machine.enqueue(segment(memo(2), 0))

    let files = machine.discard(memo(1))
    #expect(files.count == 2)
    #expect(machine.items.isEmpty)
    #expect(machine.entries.keys.map(\.memoID) == [memo(2)])
    let r14 = machine.enqueue(segment(memo(1), 2))
    #expect(!r14, "a take still closing cannot bring the memo back")
    let r15 = machine.enqueueItem(voiceItem(memo(1)))
    #expect(!r15)
  }

  @Test func theQueueIsOldestFirstAndRecognisesARecordingTake() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(2), queuedAt: t0.addingTimeInterval(10)))
    machine.enqueueItem(voiceItem(memo(1), queuedAt: t0))
    #expect(machine.queue().map(\.id) == [memo(1), memo(2)])
    #expect(machine.queue().map(\.status) == [.recording, .waiting])
    machine.finishMemo(memo(1), segmentCount: 1)
    #expect(machine.queue().first?.status == .waiting)
  }

  @Test func relaunchRestoresTheQueueAndPutsTransfersInFlightBackToPending() {
    var before = machine()
    before.enqueueItem(textItem(memo(1), text: "kept"))
    before.enqueueItem(textItem(memo(2), text: "failed"))
    _ = before.dispatch(now: t0, inFlight: 0)  // both create calls "in flight"
    before.createFailed(memo(2), now: t0, reason: "offline")

    let restored = machine(before.record)
    #expect(restored.items[memo(1)]?.create == .pending)
    #expect(restored.items[memo(2)]?.create == .failed(retryAt: t0.addingTimeInterval(2)))
    #expect(restored.items[memo(1)]?.kind == .text("kept"))
    #expect(restored.queue().map(\.id) == [memo(1), memo(2)])
  }

  @Test func relaunchFinishesATakeThatWasRecordingWithItsContiguousSegments() {
    var before = machine()
    before.enqueueItem(voiceItem(memo(1)))
    before.enqueue(segment(memo(1), 0))
    before.enqueue(segment(memo(1), 1))
    before.enqueue(segment(memo(1), 3))  // a hole: the take is what is contiguous from 0

    let restored = machine(before.record)
    #expect(restored.memos[memo(1)]?.segmentCount == 2)
    #expect(restored.queue().first?.status == .waiting)
  }

  @Test func relaunchHoldsATakeThatNeverClosedASegmentHiddenUntilTheSweepSettlesIt() {
    var before = machine()
    before.enqueueItem(voiceItem(memo(1)))
    var restored = machine(before.record)
    #expect(restored.queue().isEmpty, "not shown as a live take")

    let dropped = restored.settleEmptyRecoveries()
    #expect(dropped == [memo(1)])
    #expect(restored.items.isEmpty, "nothing was found for it")
  }

  @Test func theSweepMayAdoptIndexZeroOfATakeKilledInItsFirstSegment() {
    var before = machine()
    before.enqueueItem(voiceItem(memo(1)))
    var restored = machine(before.record)

    let second = restored.adopt(segment(memo(1), 1))
    let first = restored.adopt(segment(memo(1), 0))
    #expect(!second, "only the first segment can be the take")
    #expect(first)
    #expect(restored.memos[memo(1)]?.segmentCount == 1)
    let grown = restored.adopt(segment(memo(1), 1))
    #expect(grown, "a second file of the killed take grows it")
    let dropped = restored.settleEmptyRecoveries()
    #expect(dropped.isEmpty, "adopted: nothing to drop")
    #expect(restored.items[memo(1)] != nil)
  }

  @Test func aLiveTakeIsNeverTakenForAnEmptyRecovery() {
    var live = machine()
    live.enqueueItem(voiceItem(memo(1)))

    let dropped = live.settleEmptyRecoveries()
    #expect(dropped.isEmpty)
    #expect(live.queue().first?.status == .recording)
  }

  @Test func aRecordWrittenBeforeItemsExistedStillDecodes() throws {
    let json = Data(#"{"entries":[],"memos":[],"nextSequence":4}"#.utf8)
    let record = try JSONDecoder().decode(OutboxRecord.self, from: json)
    #expect(record.items.isEmpty)
    #expect(record.nextSequence == 4)
  }

  @Test func theRecordRoundTripsThroughJSON() throws {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1), text: "round trip", threadID: "thread-1"))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.createFailed(memo(1), now: t0, permanent: true, reason: "refused")
    let data = try JSONEncoder().encode(machine.record)
    #expect(try JSONDecoder().decode(OutboxRecord.self, from: data) == machine.record)
  }
}
