import Foundation

/// The persistent upload queue: one entry per (memo, segment), at most
/// `OutboxPolicy.maxConcurrentUploads` transfers in flight, retries with exponential backoff.
///
/// All I/O goes through injected ports (`OutboxStore`, `SegmentUploader`, `CaptureClock`); the decisions
/// live in `OutboxStateMachine`. Call `shutdown()` when done: it cancels the in-flight transfers and
/// the retry timer this actor owns.
public actor Outbox: SegmentOutbox {
  private enum TransferID: Hashable {
    case creation(MemoID)
    case segment(SegmentKey)
    case completion(MemoID)
    case deletion(MemoID)
    case image(SegmentKey)

    var memoID: MemoID {
      switch self {
      case .creation(let id), .completion(let id), .deletion(let id): id
      case .segment(let key), .image(let key): key.memoID
      }
    }
  }

  private var machine: OutboxStateMachine
  private let store: any OutboxStore
  private let uploader: any SegmentUploader
  private let clock: any CaptureClock
  private let deletesFilesWhenDone: Bool
  /// The server the uploader sends to right now (a digest of its URL), `nil` when it is not known or not connected. Items are
  /// bound to it when they are queued, and work bound to another server is held back (`OutboxItem.serverKey`).
  private let serverKey: @Sendable () -> String?
  /// Where a save that starts to fail is reported (the device log).
  private let events: any CaptureEvents

  private var inFlight: [TransferID: Task<Void, Never>] = [:]
  private var wakeTask: Task<Void, Never>?
  private var wakeDeadline: Date?
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []
  private var finishing = 0
  /// Transfers handed out by `dispatch` whose state is being saved: counted against the concurrency cap until they start.
  private var starting = 0
  private var isFlushing = false
  private var flushWaiters: [(generation: Int, continuation: CheckedContinuation<Bool, Never>)] = []
  /// Every `persist()` call takes the next number; a save carries the highest number requested when its snapshot was taken,
  /// so a call knows its own change is on disk when `savedThrough` has reached its number.
  private var requested = 0
  private var savedThrough = 0
  private var isDirty = false
  /// Segments held back from upload, with the number of the `persist()` call that will carry them.
  private var unsavedSegments: [SegmentKey: Int] = [:]
  /// The same for pictures.
  private var unsavedImages: [SegmentKey: Int] = [:]
  private var lastSaveError: String?
  private var saveRetry: Task<Void, Never>?
  private let policy: OutboxPolicy
  /// Segment files no queue entry needs any more. Deleted once a save that no longer lists them has landed: if the write
  /// fails, the record on disk still names them and a relaunch needs them.
  private var obsoleteFiles: [(url: URL, generation: Int)] = []
  private var isShutDown = false
  private var sweptStrays: [URL] = []
  private var strayStore: (any SegmentFileStore)?
  private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]

  /// - Parameter deletesFilesWhenDone: Remove a memo's segment files once `complete` succeeded (tests that read them turn it off).
  /// Loads the persisted queue. Entries that were uploading when the app died return to pending.
  /// Call `resume()` to continue sending.
  public init(
    store: any OutboxStore,
    uploader: any SegmentUploader,
    clock: any CaptureClock,
    policy: OutboxPolicy = OutboxPolicy(),
    deletesFilesWhenDone: Bool = true,
    serverKey: @escaping @Sendable () -> String? = { nil },
    events: any CaptureEvents = NoCaptureEvents()
  ) async throws {
    self.events = events
    self.serverKey = serverKey
    self.deletesFilesWhenDone = deletesFilesWhenDone
    self.policy = policy
    self.store = store
    self.uploader = uploader
    self.clock = clock
    machine = OutboxStateMachine(record: try await store.load(), policy: policy)
  }

  // MARK: SegmentOutbox

  public func enqueue(_ segment: ClosedSegment) async {
    // Withheld from upload until a save that carries it has landed (`persist()` releases it): a segment the server has but
    // the queue file does not know is lost to a crash, and its file is orphaned. A failed save is retried on a timer and
    // shows in `saveFailure()`.
    guard machine.enqueue(segment, withheld: true) else { return }
    unsavedSegments[SegmentKey(memoID: segment.memoID, index: segment.index)] = requested + 1
    await persist()
    await resume()
  }

  /// A finished take whose record could not be saved is recoverable (a relaunch finishes it with the segments on disk), so
  /// its `complete` is not held; the save is retried and the failure shown like any other.
  public func finishMemo(_ memoID: MemoID, segmentCount: Int) async {
    machine.finishMemo(memoID, segmentCount: segmentCount)
    await persist()
    await resume()
  }

  /// Holds back the `complete` of a take until `releaseCompletion(_:)`, or drops it with `discard(_:)`.
  public func holdCompletion(_ memoID: MemoID) {
    machine.holdCompletion(memoID)
  }

  public func releaseCompletion(_ memoID: MemoID) async {
    machine.releaseCompletion(memoID)
    await persist()
    await resume()
  }

  // MARK: Items

  /// Changes the preset of a take that is not sent yet and saves it with the item.
  public func setPreset(_ preset: String?, for memoID: MemoID) async {
    guard machine.setPreset(preset, for: memoID) else { return }
    await persist()
  }

  /// Queues a whole memo or message and starts sending it. `false` when the memo id is already queued or done.
  /// Throws `OutboxError.notSaved` when the queue could not be written (a full disk, an I/O error): the item is taken
  /// back out, so nothing is "queued" that a kill would lose, and the caller keeps what the user typed.
  ///
  /// `images` are the memo's pictures (their files written already): they are queued with the item in one step, so the item's `create`
  /// can never go out before they are known, and it goes out only once every one is uploaded. A failed save takes them back out too
  /// (the caller keeps the files).
  @discardableResult
  public func enqueueItem(_ item: OutboxItem, images: [OutboxImage] = []) async throws -> Bool {
    // Withheld from dispatch while the save is out: another call can run `resume()` at the suspension, and the server must
    // not create a memo the caller is about to be told the queue refused.
    // Bound to the server configured now, read here in the actor and never again: the item is the user's hand-over to this
    // server, whatever the connection does afterwards.
    var item = item
    if item.serverKey == nil { item.serverKey = serverKey() }
    guard machine.enqueueItem(item, withheld: true) else { return false }
    for image in images { machine.enqueueImage(image, withheld: true) }
    guard await persist() else {
      // No save that carries this item landed. Take it out and say so on disk too, in case another caller's save wrote it
      // between the failure and now: an item the caller was told was refused must not come back after a relaunch.
      machine.withdrawItem(item.memoID)
      for image in images { machine.withdrawImage(image.key) }
      await persist()
      throw OutboxError.notSaved
    }
    machine.release(item.memoID)
    for image in images { machine.releaseImage(image.key) }
    await resume()
    return true
  }

  /// Adds a picture to a take that is not completed yet and starts uploading it once a save that carries it has landed (a take
  /// in progress: the pictures go up while it is still recording). `false` when the picture is known, the memo is done or its
  /// `complete` has gone out.
  @discardableResult
  public func enqueueImage(_ image: OutboxImage) async -> Bool {
    guard machine.enqueueImage(image, withheld: true) else { return false }
    unsavedImages[image.key] = requested + 1
    await persist()
    await resume()
    return true
  }

  /// Queues the picture at `fileURL` as the next picture of a memo (a take in progress). The file is written already and is the
  /// outbox's from here: it is deleted once the memo is done or the picture removed. `nil` when the memo no longer takes pictures.
  public func addImage(memoID: MemoID, fileURL: URL, byteCount: Int, contentType: String = "image/jpeg") async
    -> OutboxImage?
  {
    let image = OutboxImage(
      memoID: memoID, index: machine.nextImageIndex(for: memoID), fileURL: fileURL, byteCount: byteCount,
      contentType: contentType)
    return await enqueueImage(image) ? image : nil
  }

  /// Takes a picture back out (the user removed it) and deletes its file once the save that no longer lists it has landed. A
  /// transfer on the wire is cancelled.
  public func removeImage(_ key: SegmentKey) async {
    inFlight[.image(key)]?.cancel()
    guard let file = machine.removeImage(key) else { return }
    unsavedImages[key] = nil
    retire([file])
    await persist()
    await resume()
  }

  /// Sends a failed or stalled item again now, with a fresh attempt count.
  public func retryNow(_ memoID: MemoID) async {
    guard machine.retryNow(memoID) else { return }
    await persist()
    await resume()
  }

  /// Tries every transfer that is waiting out a backoff now (the connection changed, the app came to the front), without
  /// touching its attempt count. Stalled transfers wait for `retryNow`.
  public func retryBackedOff() async {
    if machine.retryBackedOff() { await persist() }
    await resume()
  }

  /// A connection was saved: tries again what stalled because the server refused the device token
  /// (`OutboxStateMachine.retryRefusedToken`).
  public func retryRefusedToken() async {
    guard machine.retryRefusedToken() else { return }
    await persist()
    await resume()
  }

  /// Drops the item and everything queued for it, and deletes its segment files. A transfer already on the wire is
  /// cancelled. A take whose memo the server may already have is deleted there too: the `DELETE` is queued like any other
  /// transfer (it survives a relaunch and is retried until the server answers) and goes out after a `create` that was on
  /// the wire has ended, so it cannot overtake the request that makes the memo. A late segment or `complete` for that memo
  /// is a 409 the server gives; nothing of the memo is queued any more, so it is dropped, never a stall.
  ///
  /// `true` when a save that no longer lists the memo has landed (its queued segment files are then deleted); `false` when the
  /// write failed and the record on disk still names them. A caller that deletes files of its own waits for `true`.
  @discardableResult
  public func discard(_ memoID: MemoID) async -> Bool {
    let deleteOnServer = machine.needsServerDelete(memoID)
    let creating = inFlight[.creation(memoID)]
    for (id, task) in inFlight where id.memoID == memoID { task.cancel() }
    retire(machine.discard(memoID, deleteOnServer: deleteOnServer))
    unsavedSegments = unsavedSegments.filter { $0.key.memoID != memoID }
    unsavedImages = unsavedImages.filter { $0.key.memoID != memoID }
    let saved = await persist()
    await creating?.value
    machine.releaseDeletion(memoID)
    await resume()
    return saved
  }

  /// The user stops trying to remove a discarded take's memo from the server (its `DELETE` stalled and stays in the queue until
  /// they do, or until a retry succeeds).
  public func abandonDeletion(_ memoID: MemoID) async {
    inFlight[.deletion(memoID)]?.cancel()
    machine.abandonDeletion(memoID)
    await persist()
    await resume()
  }

  /// The memo left the queue because it was discarded in this run, not because the server has it complete.
  public func wasDiscarded(_ memoID: MemoID) -> Bool { machine.wasDiscarded(memoID) }

  /// The queue for the UI, oldest first.
  public func queue() -> [OutboxQueueItem] { machine.queue() }

  /// A stream that yields once per saved change (queue or state), for as long as the consumer iterates.
  public func changes() -> AsyncStream<Void> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      guard let self else { return }
      Task { await self.removeObserver(id) }
    }
    return stream
  }

  private func removeObserver(_ id: UUID) {
    observers[id] = nil
  }

  // MARK: Driving

  /// Starts every transfer that is due and arms the retry timer.
  public func resume() async {
    guard !isShutDown else { return }
    let now = await clock.now()
    guard !isShutDown else { return }  // shut down while the clock was answering
    let work = machine.dispatch(now: now, inFlight: inFlight.count + starting, serverKey: serverKey())
    if !work.isEmpty {
      // The dispatched state is saved before anything goes out: a kill with a create on the wire must leave
      // `createMayHaveLanded` on disk, or a later discard would not delete a memo the server may have.
      starting += work.count
      let saved = await persist()
      starting -= work.count
      if saved {
        for item in work where isStillDispatched(item) && !isShutDown { start(item) }
      } else {
        // Nothing went out on a state the disk does not have; the save is retried on its timer, which resumes the work.
        machine.revertDispatch(work)
      }
    }
    scheduleWake(after: now)
    resolveIdleWaiters()
  }

  /// The save is a suspension: the item may have been discarded, retried or finished meanwhile, in which case it is not
  /// sent (a create for a discarded take would land after its `DELETE`).
  private func isStillDispatched(_ work: OutboxWork) -> Bool {
    switch work {
    case .create(let item): machine.items[item.memoID]?.create == .uploading
    case .upload(let segment):
      machine.entries[SegmentKey(memoID: segment.memoID, index: segment.index)]?.state == .uploading
    case .uploadImage(let image): machine.images[image.key]?.state == .uploading
    case .complete(let memoID, _): machine.memos[memoID]?.completion == .uploading
    case .delete(let memoID): machine.deletions[memoID]?.state == .uploading
    }
  }

  /// Dispatches due work, then returns once no transfer is in flight and the store is flushed.
  /// Transfers waiting for a retry deadline do not hold it up.
  public func settled() async {
    await resume()
    guard !isIdle else { return }
    await withCheckedContinuation { idleWaiters.append($0) }
  }

  public func shutdown() {
    isShutDown = true
    saveRetry?.cancel()
    saveRetry = nil
    wakeTask?.cancel()
    wakeTask = nil
    wakeDeadline = nil
    for task in inFlight.values { task.cancel() }
    for observer in observers.values { observer.finish() }
    observers = [:]
    // Nothing will settle or save for these any more: a caller blocked in `settled()` or on a coalesced `persist()` must not
    // wait forever. A `persist()` waiter learns whether its own state reached the disk.
    let flushing = flushWaiters
    flushWaiters = []
    for waiter in flushing { waiter.continuation.resume(returning: savedThrough >= waiter.generation) }
    let idle = idleWaiters
    idleWaiters = []
    for waiter in idle { waiter.resume() }
  }

  /// Why the last save failed, or `nil` when the queue on disk is current.
  public func saveFailure() -> String? { lastSaveError }

  /// Current queue, oldest first.
  public func entries() -> [OutboxEntry] { machine.record.entries }
  public func memos() -> [OutboxMemo] { machine.record.memos }
  public func items() -> [OutboxItem] { machine.record.items }
  public func images() -> [OutboxImage] { machine.record.images }

  // MARK: Startup sweep (`OutboxSweep.swift`)

  /// The segment files the queue still needs: those of its entries, and those waiting for the save that retires them.
  func segmentFileNames() -> Set<String> {
    Set(machine.entries.values.map(\.segment.fileURL.lastPathComponent)).union(
      obsoleteFiles.map(\.url.lastPathComponent))
  }

  /// Takes in a segment file the saved queue never named (see `OutboxStateMachine.adopt`), held back until the next save.
  func adoptSwept(_ segment: ClosedSegment) -> Bool {
    guard machine.adopt(segment) else { return false }
    unsavedSegments[SegmentKey(memoID: segment.memoID, index: segment.index)] = requested + 1
    return true
  }

  /// Ends the recovery of takes that held no segment: the ones the sweep found no file for are dropped. `true` when any was.
  func settleEmptyRecoveries() -> Bool { !machine.settleEmptyRecoveries().isEmpty }

  /// What the last sweep could neither attach nor move (`SweepReport.stuck`), and the store that can describe it.
  func noteStrays(_ urls: [URL], in files: any SegmentFileStore) {
    sweptStrays = urls
    strayStore = files
  }

  /// The files the last startup sweep left in the capture directory because it could not move them (a full disk, a read-only
  /// volume), those still there, for Settings to list. They are tried again at the next launch.
  public func strayFiles() async -> [SetAsideFile] {
    guard let strayStore, !sweptStrays.isEmpty else { return [] }
    return await strayStore.describe(sweptStrays)
  }

  /// The queue files earlier resets set aside (they may name segment files the sweep must leave alone).
  func setAsideQueueFiles() async -> [URL] { await store.quarantined() }

  // MARK: Internals

  private var isIdle: Bool { inFlight.isEmpty && finishing == 0 && starting == 0 && !isFlushing }

  private func start(_ work: OutboxWork) {
    let id: TransferID
    switch work {
    case .create(let item): id = .creation(item.memoID)
    case .upload(let segment): id = .segment(SegmentKey(memoID: segment.memoID, index: segment.index))
    case .uploadImage(let image): id = .image(image.key)
    case .complete(let memoID, _): id = .completion(memoID)
    case .delete(let memoID): id = .deletion(memoID)
    }
    let server = machine.boundServer(of: work)
    let preset: String?
    if case .complete(let memoID, _) = work { preset = machine.items[memoID]?.preset } else { preset = nil }
    // The pictures of the memo as they are now: every one is up, or the state machine would not have handed the work out.
    let refs = machine.imageRefs(of: id.memoID)
    // Owned by `inFlight` and cancelled by `shutdown()`.
    inFlight[id] = Task { [uploader] in
      let outcome: Result<String?, any Error>
      do {
        // The client checks the server at the moment it picks its target (`OutboxTransfer`).
        let ref: String? = try await OutboxTransfer.$serverKey.withValue(server) {
          switch work {
          case .create(var item):
            item.imageRefs = refs
            try await uploader.create(item)
          case .upload(let segment): try await uploader.upload(segment)
          case .uploadImage(let image): return try await uploader.uploadImage(image)
          case .complete(let memoID, let count):
            try await uploader.complete(memoID: memoID, segmentCount: count, preset: preset, images: refs)
          case .delete(let memoID): try await uploader.delete(memoID: memoID)
          }
          return nil
        }
        outcome = .success(ref)
      } catch {
        outcome = .failure(error)
      }
      await self.finished(id, outcome)
    }
  }

  private func finished(_ id: TransferID, _ outcome: Result<String?, any Error>) async {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    // Counted so `settled()` does not return between this transfer ending and the follow-up dispatch.
    finishing += 1
    let now = await clock.now()
    inFlight[id] = nil
    // Nothing was sent to the wrong server: the transfer goes back as it was, like a cancelled one.
    var wrongServer = false
    if case .failure(let error) = outcome, error is WrongServerError { wrongServer = true }
    let cancelled = Task.isCancelled || isShutDown || wrongServer
    switch (id, outcome) {
    case (.creation(let memoID), .success):
      // A typed memo is done once the server has it, and so are its pictures; a take keeps them until its `complete`.
      if deletesFilesWhenDone, case .text? = machine.items[memoID]?.kind { retire(machine.imageFiles(of: memoID)) }
      machine.createSucceeded(memoID)
    case (.creation(let memoID), .failure) where wrongServer: machine.createBounced(memoID)
    case (.creation(let memoID), .failure) where cancelled: machine.createCancelled(memoID)
    case (.creation(let memoID), .failure(let error as UnknownImagesError)):
      Log.outbox.error("create refused, the server lacks \(error.refs.count) pictures: uploading them again")
      let requeued = machine.imagesExpired(memoID, unknown: error.refs)
      machine.createFailed(memoID, now: now, permanent: !requeued, reason: error.message)
    case (.creation(let memoID), .failure(let error)):
      Log.outbox.error("create failed: \(String(describing: error), privacy: .public)")
      machine.createFailed(
        memoID, now: now, permanent: Self.isPermanent(error), transient: Self.isTransient(error),
        refusedToken: Self.isRefusedToken(error), reason: Self.reason(error))
    case (.segment(let key), .success): machine.uploadSucceeded(key)
    case (.segment(let key), .failure) where cancelled: machine.uploadCancelled(key)
    case (.segment(let key), .failure(let error)):
      Log.outbox.error("upload failed: \(String(describing: error), privacy: .public)")
      machine.uploadFailed(
        key, now: now, permanent: Self.isPermanent(error), transient: Self.isTransient(error),
        refusedToken: Self.isRefusedToken(error), reason: Self.reason(error))
    case (.image(let key), .success(let ref)):
      if let ref { machine.imageUploaded(key, ref: ref) } else { machine.imageCancelled(key) }
    case (.image(let key), .failure) where cancelled: machine.imageCancelled(key)
    case (.image(let key), .failure(let error)):
      Log.outbox.error("picture upload failed: \(String(describing: error), privacy: .public)")
      machine.imageFailed(
        key, now: now, permanent: Self.isPermanent(error), transient: Self.isTransient(error),
        refusedToken: Self.isRefusedToken(error), reason: Self.reason(error))
    case (.completion(let memoID), .success):
      // The server acknowledged the memo: its segment files are no longer needed, once the state that says so is saved.
      if deletesFilesWhenDone {
        retire(
          machine.entries.values.filter { $0.key.memoID == memoID }.map(\.segment.fileURL)
            + machine.imageFiles(of: memoID))
      }
      machine.completeSucceeded(memoID)
    case (.completion(let memoID), .failure) where wrongServer: machine.completeBounced(memoID)
    case (.completion(let memoID), .failure) where cancelled: machine.completeCancelled(memoID)
    case (.completion(let memoID), .failure(let error as MissingSegmentsError)):
      Log.outbox.error("complete refused, the server lacks \(error.indices.count) segments: sending them again")
      machine.completeMissingSegments(memoID, missing: error.indices, now: now, reason: error.message)
    case (.completion(let memoID), .failure(let error as UnknownImagesError)):
      Log.outbox.error("complete refused, the server lacks \(error.refs.count) pictures: uploading them again")
      let requeued = machine.imagesExpired(memoID, unknown: error.refs)
      machine.completeFailed(memoID, now: now, permanent: !requeued, reason: error.message)
    case (.completion(let memoID), .failure(let error)):
      Log.outbox.error("complete failed: \(String(describing: error), privacy: .public)")
      machine.completeFailed(
        memoID, now: now, permanent: Self.isPermanent(error), transient: Self.isTransient(error),
        refusedToken: Self.isRefusedToken(error), reason: Self.reason(error))
    case (.deletion(let memoID), .success): machine.deleteSucceeded(memoID)
    case (.deletion(let memoID), .failure) where cancelled: machine.deleteCancelled(memoID)
    case (.deletion(let memoID), .failure(let error)):
      Log.outbox.error("delete failed: \(String(describing: error), privacy: .public)")
      machine.deleteFailed(
        memoID, now: now, permanent: Self.isPermanent(error), transient: Self.isTransient(error),
        refusedToken: Self.isRefusedToken(error), reason: Self.reason(error))
    }
    await persist()
    await resume()
    finishing -= 1
    resolveIdleWaiters()
  }

  /// Called right before the `persist()` that records why the files are obsolete, so that call's number is the next one.
  /// Saves again on a growing delay until a save lands, then lets whatever it released go out. One timer at a time.
  private func retrySave() {
    guard saveRetry == nil, !isShutDown else { return }
    // Owned by `saveRetry`; ends with the first save that lands and is cancelled by `shutdown()`.
    saveRetry = Task { [clock, policy] in
      var attempt = 0
      while !Task.isCancelled {
        attempt += 1
        let wake = (await clock.now()).addingTimeInterval(policy.delay(forAttempt: attempt))
        do { try await clock.sleep(until: wake) } catch { break }
        if await self.persist() { break }
      }
      await self.saveRetryEnded()
    }
  }

  private func saveRetryEnded() async {
    saveRetry = nil
    await resume()
  }

  private func retire(_ files: [URL]) {
    obsoleteFiles.append(contentsOf: files.map { ($0, requested + 1) })
  }

  private static func isPermanent(_ error: any Error) -> Bool { error is PermanentTransferError }

  private static func isTransient(_ error: any Error) -> Bool { error is TransientTransferError }

  private static func isRefusedToken(_ error: any Error) -> Bool { error is RefusedTokenError }

  private static func reason(_ error: any Error) -> String {
    if let refused = error as? RefusedTokenError { return refused.message }
    if let permanent = error as? PermanentTransferError { return permanent.message }
    if let transient = error as? TransientTransferError { return transient.message }
    return String(describing: error)
  }

  private func scheduleWake(after now: Date) {
    let deadline = machine.nextWake(after: now)
    guard deadline != wakeDeadline else { return }
    wakeTask?.cancel()
    wakeDeadline = deadline
    guard let deadline else {
      wakeTask = nil
      return
    }
    // Owned by `wakeTask`; replaced here and cancelled by `shutdown()`.
    wakeTask = Task { [clock] in
      do { try await clock.sleep(until: deadline) } catch { return }
      await self.wakeFired(deadline)
    }
  }

  private func wakeFired(_ deadline: Date) async {
    if wakeDeadline == deadline { wakeDeadline = nil }
    await resume()
  }

  /// Returns once the latest state is saved.
  public func flush() async {
    await persist()
  }

  /// Saves the latest state. Concurrent callers coalesce into one flush loop, so an older snapshot can never overwrite a
  /// newer one; every caller returns after the latest state is saved. The answer is whether a save that was started after
  /// this call (so it carries this call's change) landed: a failure of a later save does not undo an earlier one.
  @discardableResult
  func persist() async -> Bool {
    requested += 1
    let mine = requested
    isDirty = true
    if isFlushing {
      return await withCheckedContinuation { flushWaiters.append((mine, $0)) }
    }
    isFlushing = true
    while isDirty {
      isDirty = false
      let generation = requested
      do {
        try await store.save(machine.record)
        savedThrough = max(savedThrough, generation)
        lastSaveError = nil
      } catch {
        Log.outbox.error("outbox save failed: \(String(describing: error), privacy: .public)")
        // Once when saving starts to fail, not once per retry.
        if lastSaveError == nil { reportSaveFailure(error) }
        lastSaveError = String(describing: error)
      }
    }
    isFlushing = false
    for (key, generation) in unsavedSegments where generation <= savedThrough {
      machine.release(key)
      unsavedSegments[key] = nil
    }
    for (key, generation) in unsavedImages where generation <= savedThrough {
      machine.releaseImage(key)
      unsavedImages[key] = nil
    }
    if lastSaveError != nil { retrySave() }
    let (due, later) = (
      obsoleteFiles.filter { $0.generation <= savedThrough }, obsoleteFiles.filter { $0.generation > savedThrough }
    )
    for file in due { try? FileManager.default.removeItem(at: file.url) }
    obsoleteFiles = later
    for observer in observers.values { observer.yield() }
    let waiters = flushWaiters
    flushWaiters = []
    for waiter in waiters { waiter.continuation.resume(returning: savedThrough >= waiter.generation) }
    resolveIdleWaiters()
    return savedThrough >= mine
  }

  /// The error's type, domain and code, never its message (it names file paths).
  private func reportSaveFailure(_ error: any Error) {
    let underlying = error as NSError
    events.event(
      "outbox.save.failed", memoID: nil, error: true,
      [
        "error.type": .string(String(describing: type(of: error))), "error.domain": .string(underlying.domain),
        "error.code": .int(underlying.code),
      ])
  }

  private func resolveIdleWaiters() {
    guard isIdle else { return }
    let waiters = idleWaiters
    idleWaiters = []
    for waiter in waiters { waiter.resume() }
  }
}
