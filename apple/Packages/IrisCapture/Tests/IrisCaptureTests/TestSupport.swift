import Foundation
import Testing

@testable import IrisCapture

func memo(_ n: UInt8) -> MemoID {
  MemoID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
}

func segment(_ memoID: MemoID, _ index: Int, duration: TimeInterval = 10) -> ClosedSegment {
  ClosedSegment(
    memoID: memoID, index: index, fileURL: URL(fileURLWithPath: "/tmp/iris-test/\(index).m4a"),
    byteCount: 1_000, duration: duration)
}

func temporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appending(path: "iris-capture-tests-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

struct UploadFailure: Error {}

/// Waits for what another task does, but never forever: records an issue after `seconds`. The answer says whether it held; a test
/// that would go on to wait for more `#require`s it.
func waitUntil(
  seconds: Double = 30, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + .seconds(seconds)
  while !Task.isCancelled, ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(1))
  }
  let held = await condition()
  if !held { Issue.record("the condition did not hold within \(seconds) s", sourceLocation: sourceLocation) }
  return held
}

/// The deadline of `inTime` passed.
struct TimedOut: Error {}

/// Runs `work` against a deadline, for a wait that ignores cancellation (a task's `value`, a continuation in production code),
/// which `.timeLimit` cannot end. A wait that is late is abandoned and the test goes red by name.
@discardableResult
func inTime<T: Sendable>(
  seconds: Double = 30, sourceLocation: SourceLocation = #_sourceLocation,
  _ work: @escaping @Sendable () async throws -> T
) async throws -> T {
  let (stream, continuation) = AsyncStream.makeStream(of: Result<T, any Error>?.self)
  let worker = Task {
    do { continuation.yield(.success(try await work())) } catch { continuation.yield(.failure(error)) }
  }
  let timer = Task {
    try? await Task.sleep(for: .seconds(seconds))
    continuation.yield(nil)
  }
  defer { timer.cancel() }
  var iterator = stream.makeAsyncIterator()
  guard case .some(.some(let result)) = await iterator.next() else {
    worker.cancel()
    Issue.record("the wait did not end within \(seconds) s", sourceLocation: sourceLocation)
    throw TimedOut()
  }
  return try result.get()
}

extension Outbox {
  /// `settled()` with a deadline. A late one records an issue and returns false, so the test goes on to its end. A polling loop
  /// stops on false, or it waits the deadline once per pass.
  @discardableResult
  func settledInTime(sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
    let settled: Void? = try? await inTime(sourceLocation: sourceLocation) { await self.settled() }
    return settled != nil
  }
}

/// A scriptable `SegmentUploader` fake: scripted failures, optional holding of uploads, ordered log.
actor TestUploader: SegmentUploader {
  struct CompleteCall: Equatable {
    let memoID: MemoID
    let segmentCount: Int
  }

  private(set) var attempts: [SegmentKey: Int] = [:]
  private(set) var created: [OutboxItem] = []
  private(set) var createAttempts = 0
  private(set) var uploaded: [SegmentKey] = []
  private(set) var completed: [CompleteCall] = []
  /// The preset each successful `complete` carried, in order.
  private(set) var completedPresets: [String?] = []
  private(set) var deleted: [MemoID] = []
  private(set) var deleteAttempts = 0
  /// The pictures that went up, in order, and the references each `complete` named.
  private(set) var uploadedImages: [SegmentKey] = []
  private(set) var imageAttempts: [SegmentKey: Int] = [:]
  private(set) var completedImages: [[String]] = []
  private var imageFailuresLeft: [SegmentKey: Int] = [:]
  private var imageRefusalsLeft: [SegmentKey: Int] = [:]
  private var unknownImageCreates: [[String]] = []
  private var unknownImageCompletes: [[String]] = []
  private(set) var maxInFlight = 0
  private(set) var started = 0
  /// "upload" / "complete" in call order, to assert gating.
  private(set) var log: [String] = []

  private var failuresLeft: [SegmentKey: Int] = [:]
  private var completeFailuresLeft = 0
  private var missingScripts: [[Int]] = []
  private var permanentFailuresLeft: [SegmentKey: Int] = [:]
  private var checksCompletes = false
  private(set) var completeAttempts = 0
  private var createFailuresLeft = 0
  private var deleteFailuresLeft = 0
  private var deletesArePermanent = false
  private var createsArePermanent = false
  private var inFlight = 0
  private var isHolding = false
  private var holdsCreates = false
  private var held: [CheckedContinuation<Void, Never>] = []

  func failNext(_ times: Int, for key: SegmentKey) { failuresLeft[key] = times }

  /// The next `times` uploads of the picture fail and are retried (no network), or are refused for good.
  func failNextImage(_ times: Int, for key: SegmentKey) { imageFailuresLeft[key] = times }
  func refuseNextImage(_ times: Int, for key: SegmentKey) { imageRefusalsLeft[key] = times }

  /// The next create (or complete) answers 422 `unknown_image` for these references.
  func failNextCreate(unknownImages refs: [String]) { unknownImageCreates.append(refs) }
  func failNextComplete(unknownImages refs: [String]) { unknownImageCompletes.append(refs) }

  /// The next `times` uploads of the segment are refused for good (a 4xx a retry cannot change): the segment stalls.
  func refuseNext(_ times: Int, for key: SegmentKey) { permanentFailuresLeft[key] = times }

  /// `complete` answers 422 `missing_segments` with every index below its count that was never uploaded, as the server does.
  func checkCompletesAgainstUploads() { checksCompletes = true }
  func failNextCompletes(_ times: Int) { completeFailuresLeft = times }

  /// The next `complete` answers that the server lacks these segments (422 `missing_segments`), one script per call.
  func failNextComplete(missing scripts: [[Int]]) { missingScripts = scripts }

  /// The next `times` creates throw: `PermanentTransferError` when `permanent`, else a plain error that is retried.
  func failNextCreates(_ times: Int, permanent: Bool = false) {
    createFailuresLeft = times
    createsArePermanent = permanent
  }

  /// The next `times` deletes throw: `PermanentTransferError` when `permanent`, else a `TransientTransferError`.
  func failNextDeletes(_ times: Int, permanent: Bool = false) {
    deleteFailuresLeft = times
    deletesArePermanent = permanent
  }
  func hold() { isHolding = true }
  /// Creates wait (after counting as attempted) until `releaseAll()`: a request on the wire whose answer has not come.
  func holdCreates() { holdsCreates = true }

  func releaseAll() {
    isHolding = false
    holdsCreates = false
    let continuations = held
    held = []
    for continuation in continuations { continuation.resume() }
  }

  func create(_ item: OutboxItem) async throws {
    createAttempts += 1
    if holdsCreates { await withCheckedContinuation { held.append($0) } }
    if !unknownImageCreates.isEmpty {
      throw UnknownImagesError(refs: unknownImageCreates.removeFirst(), message: "no upload")
    }
    if createFailuresLeft > 0 {
      createFailuresLeft -= 1
      if createsArePermanent { throw PermanentTransferError("refused") }
      throw UploadFailure()
    }
    created.append(item)
    log.append("create")
  }

  func upload(_ segment: ClosedSegment) async throws {
    let key = SegmentKey(memoID: segment.memoID, index: segment.index)
    attempts[key, default: 0] += 1
    started += 1
    inFlight += 1
    maxInFlight = max(maxInFlight, inFlight)
    if isHolding { await withCheckedContinuation { held.append($0) } }
    inFlight -= 1
    if permanentFailuresLeft[key, default: 0] > 0 {
      permanentFailuresLeft[key, default: 0] -= 1
      throw PermanentTransferError("refused", httpStatus: 400, code: "bad_request")
    }
    if failuresLeft[key, default: 0] > 0 {
      failuresLeft[key, default: 0] -= 1
      throw UploadFailure()
    }
    uploaded.append(key)
    log.append("upload")
  }

  func complete(memoID: MemoID, segmentCount: Int, preset: String?, images: [String]) async throws {
    completeAttempts += 1
    if !unknownImageCompletes.isEmpty {
      throw UnknownImagesError(refs: unknownImageCompletes.removeFirst(), message: "no upload")
    }
    if checksCompletes {
      let held = Set(uploaded.filter { $0.memoID == memoID }.map(\.index))
      let lacking = (0..<segmentCount).filter { !held.contains($0) }
      if !lacking.isEmpty { throw MissingSegmentsError(indices: lacking, message: "segments missing") }
    }
    if !missingScripts.isEmpty {
      throw MissingSegmentsError(indices: missingScripts.removeFirst(), message: "segments missing")
    }
    if completeFailuresLeft > 0 {
      completeFailuresLeft -= 1
      throw UploadFailure()
    }
    completed.append(CompleteCall(memoID: memoID, segmentCount: segmentCount))
    completedPresets.append(preset)
    completedImages.append(images)
    log.append("complete")
  }

  func uploadImage(_ image: OutboxImage) async throws -> String {
    imageAttempts[image.key, default: 0] += 1
    if imageRefusalsLeft[image.key, default: 0] > 0 {
      imageRefusalsLeft[image.key, default: 0] -= 1
      throw PermanentTransferError("refused", httpStatus: 400, code: "bad_request")
    }
    if imageFailuresLeft[image.key, default: 0] > 0 {
      imageFailuresLeft[image.key, default: 0] -= 1
      throw TransientTransferError("offline")
    }
    uploadedImages.append(image.key)
    log.append("image")
    return "iris-image:\(image.index)-\(imageAttempts[image.key, default: 0])"
  }

  func delete(memoID: MemoID) async throws {
    deleteAttempts += 1
    if deleteFailuresLeft > 0 {
      deleteFailuresLeft -= 1
      if deletesArePermanent { throw PermanentTransferError("not deletable") }
      throw TransientTransferError("offline")
    }
    deleted.append(memoID)
    log.append("delete")
  }
}

struct OutboxHarness {
  let outbox: Outbox
  let store: InMemoryOutboxStore
  let uploader: TestUploader
  let clock: ManualClock

  init(
    record: OutboxRecord = OutboxRecord(),
    policy: OutboxPolicy = OutboxPolicy(jitter: { 0 }),
    clock: ManualClock = ManualClock(),
    uploader: TestUploader = TestUploader(),
    deletesFilesWhenDone: Bool = true,
    serverKey: @escaping @Sendable () -> String? = { nil }
  ) async throws {
    store = InMemoryOutboxStore(record: record)
    self.uploader = uploader
    self.clock = clock
    outbox = try await Outbox(
      store: store, uploader: uploader, clock: clock, policy: policy, deletesFilesWhenDone: deletesFilesWhenDone,
      serverKey: serverKey)
  }
}

func textItem(
  _ id: MemoID, text: String = "hello", mode: String = "auto", threadID: String? = nil,
  queuedAt: Date = Date(timeIntervalSince1970: 1_000_000)
) -> OutboxItem {
  OutboxItem(
    memoID: id, kind: .text(text), mode: mode, threadID: threadID, startedAt: queuedAt, queuedAt: queuedAt, title: text)
}

func voiceItem(_ id: MemoID, queuedAt: Date = Date(timeIntervalSince1970: 1_000_000)) -> OutboxItem {
  OutboxItem(
    memoID: id, kind: .voice, mode: "auto", startedAt: queuedAt, queuedAt: queuedAt, title: "Voice memo")
}
