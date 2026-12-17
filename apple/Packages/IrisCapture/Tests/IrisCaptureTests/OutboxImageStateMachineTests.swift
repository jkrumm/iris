import Foundation
import Testing

@testable import IrisCapture

/// The pictures of a memo: uploaded on their own, and the memo's `create` (typed) or `complete` (take) waits for all of them.
struct OutboxImageStateMachineTests {
  let t0 = Date(timeIntervalSince1970: 1_000_000)
  let policy = OutboxPolicy(
    maxConcurrentUploads: 2, baseDelay: 2, maxDelay: 300, jitterFraction: 0.25, maxAttempts: 3, jitter: { 0 })

  private func machine(_ record: OutboxRecord = OutboxRecord()) -> OutboxStateMachine {
    OutboxStateMachine(record: record, policy: policy)
  }

  private func image(_ id: MemoID, _ index: Int) -> OutboxImage {
    OutboxImage(
      memoID: id, index: index, fileURL: URL(fileURLWithPath: "/tmp/iris-test/\(id.uuidString)-img-\(index).jpg"),
      byteCount: 100)
  }

  @Test func aTypedMemoIsCreatedOnlyOnceEveryPictureIsUp() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueImage(image(memo(1), 0))
    machine.enqueueImage(image(memo(1), 1))

    let first = machine.dispatch(now: t0, inFlight: 0)
    #expect(first == [.uploadImage(sent(image(memo(1), 0))), .uploadImage(sent(image(memo(1), 1)))])

    machine.imageUploaded(SegmentKey(memoID: memo(1), index: 0), ref: "iris-image:a")
    let waiting = machine.dispatch(now: t0, inFlight: 1)
    #expect(waiting.isEmpty, "one picture is still on the wire: no create yet")

    machine.imageUploaded(SegmentKey(memoID: memo(1), index: 1), ref: "iris-image:b")
    let next = machine.dispatch(now: t0, inFlight: 0)
    guard case .create(let item)? = next.first else {
      Issue.record("expected the create")
      return
    }
    #expect(item.memoID == memo(1))
    #expect(machine.imageRefs(of: memo(1)) == ["iris-image:a", "iris-image:b"], "in the order of the pictures")
  }

  /// What `dispatch` hands out: the picture marked as uploading.
  private func sent(_ image: OutboxImage) -> OutboxImage {
    var sent = image
    sent.state = .uploading
    return sent
  }

  @Test func theConcurrencyCapHoldsForPictures() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    for index in 0..<3 { machine.enqueueImage(image(memo(1), index)) }
    let first = machine.dispatch(now: t0, inFlight: 0)
    let capped = machine.dispatch(now: t0, inFlight: 2)
    #expect(first.count == 2)
    #expect(capped.isEmpty)
  }

  @Test func aWithheldPictureGoesOutOnlyAfterItsSave() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueImage(image(memo(1), 0), withheld: true)
    let held = machine.dispatch(now: t0, inFlight: 0)
    #expect(held.isEmpty)
    machine.releaseImage(SegmentKey(memoID: memo(1), index: 0))
    let released = machine.dispatch(now: t0, inFlight: 0)
    #expect(released.count == 1)
  }

  @Test func aTakeIsNotCompletedBeforeItsPicturesAreUp() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.enqueueImage(image(memo(1), 0))
    machine.finishMemo(memo(1), segmentCount: 1)
    machine.createSucceeded(memo(1))
    machine.uploadSucceeded(SegmentKey(memoID: memo(1), index: 0))

    let work = machine.dispatch(now: t0, inFlight: 0)
    #expect(work == [.uploadImage(sent(image(memo(1), 0)))], "the picture goes up, the complete waits")
    machine.imageUploaded(SegmentKey(memoID: memo(1), index: 0), ref: "iris-image:a")
    let complete = machine.dispatch(now: t0, inFlight: 0)
    #expect(complete == [.complete(memo(1), segmentCount: 1)])
  }

  @Test func aTakeNeedsNoPicturesToComplete() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.finishMemo(memo(1), segmentCount: 1)
    machine.createSucceeded(memo(1))
    machine.uploadSucceeded(SegmentKey(memoID: memo(1), index: 0))
    let work = machine.dispatch(now: t0, inFlight: 0)
    #expect(work == [.complete(memo(1), segmentCount: 1)])
  }

  @Test func aFailedPictureBacksOffAndHoldsTheMemoAndAStalledOneWaitsForRetryNow() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    let key = SegmentKey(memoID: memo(1), index: 0)
    machine.enqueueImage(image(memo(1), 0))
    _ = machine.dispatch(now: t0, inFlight: 0)

    machine.imageFailed(key, now: t0, transient: true, reason: "offline")
    let backingOff = machine.dispatch(now: t0, inFlight: 0)
    #expect(backingOff.isEmpty, "waiting out the backoff")
    #expect(machine.nextWake(after: t0) == t0.addingTimeInterval(2))
    #expect(machine.queue().first?.status == .failed(retryAt: t0.addingTimeInterval(2), reason: "offline"))
    let due = machine.dispatch(now: t0.addingTimeInterval(2), inFlight: 0)
    #expect(due.count == 1)

    machine.imageFailed(key, now: t0, permanent: true, reason: "refused")
    #expect(machine.queue().first?.status == .failed(retryAt: nil, reason: "refused"))
    let stalled = machine.dispatch(now: t0.addingTimeInterval(1000), inFlight: 0)
    #expect(stalled.isEmpty, "stalled until the user retries")
    let retried = machine.retryNow(memo(1))
    #expect(retried)
    let again = machine.dispatch(now: t0, inFlight: 0)
    #expect(again.count == 1)
  }

  @Test func theConnectionComingBackSendsBackedOffPicturesNow() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueImage(image(memo(1), 0))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.imageFailed(SegmentKey(memoID: memo(1), index: 0), now: t0, transient: true)
    let changed = machine.retryBackedOff()
    #expect(changed)
    let work = machine.dispatch(now: t0, inFlight: 0)
    #expect(work.count == 1)
  }

  @Test func theQueueSurvivesARestartWithItsPicturesAndAPictureOnTheWireIsPendingAgain() {
    var first = machine()
    first.enqueueItem(textItem(memo(1)))
    first.enqueueImage(image(memo(1), 0))
    first.enqueueImage(image(memo(1), 1))
    _ = first.dispatch(now: t0, inFlight: 0)
    first.imageUploaded(SegmentKey(memoID: memo(1), index: 0), ref: "iris-image:a")

    let record = first.record
    #expect(record.images.map(\.state) == [.uploaded, .uploading])

    var second = machine(record)
    #expect(second.images[SegmentKey(memoID: memo(1), index: 1)]?.state == .pending)
    #expect(second.imageRefs(of: memo(1)) == ["iris-image:a"])
    let work = second.dispatch(now: t0, inFlight: 0)
    #expect(work == [.uploadImage(sent(image(memo(1), 1)))], "only the one that is not up yet")
  }

  @Test func anOldRecordWithoutPicturesStillLoads() throws {
    let json = #"{"entries":[],"memos":[],"nextSequence":0}"#
    let record = try JSONDecoder().decode(OutboxRecord.self, from: Data(json.utf8))
    #expect(record.images.isEmpty)
  }

  @Test func discardingAMemoReturnsItsPictureFilesAndForgetsThem() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueImage(image(memo(1), 0))
    let files = machine.discard(memo(1))
    #expect(files == [image(memo(1), 0).fileURL])
    #expect(machine.images.isEmpty)
    let late = machine.enqueueImage(image(memo(1), 1))
    #expect(!late, "a late picture of a discarded memo is refused")
  }

  @Test func theServerNotKnowingAReferenceSendsThePicturesAgain() {
    var machine = machine()
    machine.enqueueItem(textItem(memo(1)))
    machine.enqueueImage(image(memo(1), 0))
    machine.enqueueImage(image(memo(1), 1))
    _ = machine.dispatch(now: t0, inFlight: 0)
    machine.imageUploaded(SegmentKey(memoID: memo(1), index: 0), ref: "iris-image:a")
    machine.imageUploaded(SegmentKey(memoID: memo(1), index: 1), ref: "iris-image:b")

    let requeued = machine.imagesExpired(memo(1), unknown: ["iris-image:b"])
    #expect(requeued)
    #expect(machine.images[SegmentKey(memoID: memo(1), index: 1)]?.state == .pending)
    #expect(machine.images[SegmentKey(memoID: memo(1), index: 1)]?.ref == nil)
    #expect(machine.images[SegmentKey(memoID: memo(1), index: 0)]?.ref == "iris-image:a", "the one it knows stays")
    let other = machine.imagesExpired(memo(1), unknown: ["iris-image:other"])
    #expect(!other, "a reference that is none of ours")
  }

  @Test func aPictureCanBeRemovedUntilTheCompleteHasGoneOut() {
    var machine = machine()
    machine.enqueueItem(voiceItem(memo(1)))
    machine.enqueue(segment(memo(1), 0))
    machine.enqueueImage(image(memo(1), 0))
    machine.finishMemo(memo(1), segmentCount: 1)
    let key = SegmentKey(memoID: memo(1), index: 0)
    #expect(machine.nextImageIndex(for: memo(1)) == 1)
    let removed = machine.removeImage(key)
    #expect(removed == image(memo(1), 0).fileURL)
    #expect(machine.nextImageIndex(for: memo(1)) == 1, "a removed picture's index is not handed out again")

    machine.enqueueImage(image(memo(1), 0))
    machine.createSucceeded(memo(1))
    machine.uploadSucceeded(SegmentKey(memoID: memo(1), index: 0))
    machine.imageUploaded(key, ref: "iris-image:a")
    _ = machine.dispatch(now: t0, inFlight: 0)  // the complete goes out
    let tooLate = machine.removeImage(key)
    #expect(tooLate == nil, "the server may hold the memo with its pictures")
    let refused = machine.enqueueImage(image(memo(1), 1))
    #expect(!refused)
  }
}
