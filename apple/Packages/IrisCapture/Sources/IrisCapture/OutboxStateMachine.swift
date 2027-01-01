import Foundation

/// Pure outbox logic: no I/O, no clock, no tasks. `Outbox` drives it.
///
/// A queued item (a whole memo or chat message) goes through `create` (for a take: once it has a segment or has ended), then, for a take, its segments and `complete`:
/// - item create: pending -> uploading -> uploaded (voice) or gone (text), or uploading -> failed(retryAt) -> uploading;
/// - segments: pending -> uploading -> uploaded, or uploading -> failed(retryAt) -> uploading;
/// - `complete` for a memo is handed out only once the memo is finished and every segment `0..<segmentCount` is uploaded or
///   stalled (the server then names a stalled one in its 422 `missing_segments`, and it is sent again).
///
/// A transfer that fails `policy.maxAttempts` times, or is refused for good, **stalls**: nothing is scheduled until
/// `retryNow` or `discard`. A transient failure (no network, a 5xx) backs off but never stalls, however long it lasts:
/// the attempt count then only sets the delay. Segments of a memo that has an item wait for the item's `create`; segments without an item
/// (the bare segment queue the tests drive) go out at once.
public struct OutboxStateMachine: Sendable {
  static let completedMemoLimit = 512

  private(set) var entries: [SegmentKey: OutboxEntry] = [:]
  private(set) var memos: [MemoID: OutboxMemo] = [:]
  private(set) var items: [MemoID: OutboxItem] = [:]
  private(set) var deletions: [MemoID: OutboxDeletion] = [:]
  private(set) var images: [SegmentKey: OutboxImage] = [:]
  private var nextSequence: Int
  /// Items whose first save has not landed: in the queue, but never handed out, because the caller may still be told the
  /// queue refused them. Not persisted (after a relaunch an item on disk was saved).
  private var withheld: Set<MemoID> = []
  /// Takes whose `complete` is held back (`holdCompletion(_:)`). Not persisted.
  private var heldCompletions: Set<MemoID> = []
  /// Segments whose first save has not landed: queued, but never uploaded, because a crash now would lose a segment the
  /// server already has. Not persisted.
  private var withheldSegments: Set<SegmentKey> = []
  /// Pictures whose first save has not landed: queued, but never uploaded, because a crash now would leave a copy on the
  /// server that nothing names. Not persisted.
  private var withheldImages: Set<SegmentKey> = []
  /// The highest picture index of each memo that was taken out again; only for this run, since a relaunch ends every transfer.
  private var usedImageIndex: [MemoID: Int] = [:]
  /// Deletions held back while the discarded take's `create` may still be on the wire: the `DELETE` must come after it.
  /// Not persisted (after a relaunch nothing is on the wire).
  private var withheldDeletions: Set<MemoID> = []
  /// Takes the app died in the middle of, finished by `recoverUnfinishedTakes` with the segments the saved queue had. Not
  /// persisted: only the load that recovered them may add the segment files that never made it into the saved queue.
  private var recoveredTakes: Set<MemoID> = []
  /// Takes the app died in before their first segment reached the saved queue. Their item stays, hidden from `queue()`, until
  /// the startup sweep has looked for a segment file of theirs: a force-quit in the first 10 s leaves a playable index 0 that
  /// `adopt` attaches. What the sweep leaves is dropped by `settleEmptyRecoveries()`. Not persisted.
  private var emptyRecoveredTakes: Set<MemoID> = []
  /// `createMayHaveLanded` as it was before `dispatch` handed the create out, for `revertDispatch`. Not persisted.
  private var flagBeforeDispatch: [MemoID: Bool] = [:]
  /// The same for a memo's `completeMayHaveLanded`.
  private var completeFlagBeforeDispatch: [MemoID: Bool] = [:]
  /// Memos discarded in this run, so a follower can tell a discard from a memo the server has completed.
  private var discarded: Set<MemoID> = []
  /// Oldest first; bounded so the persisted record does not grow without limit. Holds the memos that completed and the
  /// ones that were discarded: both refuse a late `enqueue`.
  private var completedMemos: [MemoID]
  private let policy: OutboxPolicy

  /// Rebuilds the machine from persisted state. Transfers that were in flight when the app died
  /// go back to pending (the server is idempotent per segment and per memo id). A take the app died in the middle of
  /// is finished with the segments it had (contiguous from 0), or dropped when it had none.
  public init(record: OutboxRecord = OutboxRecord(), policy: OutboxPolicy = OutboxPolicy()) {
    self.policy = policy
    nextSequence = record.nextSequence
    completedMemos = Array(record.completedMemos.suffix(Self.completedMemoLimit))
    for var entry in record.entries {
      if entry.state == .uploading { entry.state = .pending }
      entries[entry.key] = entry
    }
    for var memo in record.memos {
      if memo.completion == .uploading { memo.completion = .pending }
      memos[memo.memoID] = memo
    }
    for var item in record.items {
      if item.create == .uploading { item.create = .pending }
      items[item.memoID] = item
    }
    for var deletion in record.deletions {
      if deletion.state == .uploading { deletion.state = .pending }
      deletions[deletion.memoID] = deletion
    }
    for var image in record.images {
      if image.state == .uploading { image.state = .pending }
      images[image.key] = image
    }
    settleAssumedCompleteFlags()
    recoverUnfinishedTakes()
  }

  /// A memo from a record without `completeMayHaveLanded` was read as "may have landed". `complete` goes out only after the
  /// item's create succeeded and every segment is uploaded, so a queue in which either is still open proves it was not sent.
  private mutating func settleAssumedCompleteFlags() {
    for (memoID, memo) in memos where memo.completeFlagIsAssumed {
      memos[memoID]?.completeFlagIsAssumed = false
      guard let item = items[memoID] else { continue }
      let segmentOpen = entries.values.contains { $0.key.memoID == memoID && $0.state != .uploaded }
      if item.create != .uploaded || segmentOpen { memos[memoID]?.completeMayHaveLanded = false }
    }
  }

  public var record: OutboxRecord {
    OutboxRecord(
      entries: entries.values.sorted { $0.sequence < $1.sequence },
      memos: memos.values.sorted { $0.memoID.uuidString < $1.memoID.uuidString },
      items: orderedItems,
      deletions: deletions.values.sorted { $0.memoID.uuidString < $1.memoID.uuidString },
      images: images.values.sorted { ($0.memoID.uuidString, $0.index) < ($1.memoID.uuidString, $1.index) },
      nextSequence: nextSequence,
      completedMemos: completedMemos
    )
  }

  private var orderedItems: [OutboxItem] {
    items.values.sorted { ($0.queuedAt, $0.memoID.uuidString) < ($1.queuedAt, $1.memoID.uuidString) }
  }

  // MARK: Items

  /// Queues a whole memo or message. `false` when the memo id is already queued or already completed (or discarded).
  ///
  /// With `withheld`, the item is held back from `dispatch` until `release(_:)`: the caller saves the queue first and only
  /// then lets the item go out (or `withdrawItem`s it).
  @discardableResult
  public mutating func enqueueItem(_ item: OutboxItem, withheld: Bool = false) -> Bool {
    guard items[item.memoID] == nil, !completedMemos.contains(item.memoID) else { return false }
    items[item.memoID] = item
    if withheld { self.withheld.insert(item.memoID) }
    return true
  }

  /// Queues a picture of a memo, held back from `dispatch` until `release(_:)` when `withheld`. `false` when the picture is already
  /// known, the memo is already completed (or discarded), or its `complete` has been handed out: the server may hold the memo
  /// closed with the pictures it had.
  @discardableResult
  public mutating func enqueueImage(_ image: OutboxImage, withheld: Bool = false) -> Bool {
    guard !completedMemos.contains(image.memoID), images[image.key] == nil else { return false }
    if memos[image.memoID]?.completeMayHaveLanded == true { return false }
    images[image.key] = image
    if withheld { withheldImages.insert(image.key) }
    return true
  }

  /// Lets a withheld picture go out.
  public mutating func releaseImage(_ key: SegmentKey) {
    withheldImages.remove(key)
  }

  /// Takes a picture back out without a trace (its write failed).
  public mutating func withdrawImage(_ key: SegmentKey) {
    images[key] = nil
    withheldImages.remove(key)
  }

  /// The index the next picture of the memo takes: one past the highest.
  public func nextImageIndex(for memoID: MemoID) -> Int {
    let held = images.keys.filter { $0.memoID == memoID }.map(\.index).max()
    return max((held ?? -1) + 1, (usedImageIndex[memoID] ?? -1) + 1)
  }

  /// Takes a picture out of a memo that has not been completed (the user removed it); its file, `nil` when it is unknown or the
  /// memo's `complete` has gone out.
  @discardableResult
  public mutating func removeImage(_ key: SegmentKey) -> URL? {
    guard memos[key.memoID]?.completeMayHaveLanded != true, let image = images[key] else { return nil }
    // The index is not handed out again: a transfer of the removed picture may still report back for its key.
    usedImageIndex[key.memoID] = max(usedImageIndex[key.memoID] ?? -1, key.index)
    images[key] = nil
    withheldImages.remove(key)
    return image.fileURL
  }

  /// The references of the memo's pictures, in order: what `create` or `complete` names. Pictures not uploaded yet are not in it.
  public func imageRefs(of memoID: MemoID) -> [String] {
    images.values.filter { $0.memoID == memoID }.sorted { $0.index < $1.index }.compactMap(\.ref)
  }

  /// The files of the memo's pictures.
  func imageFiles(of memoID: MemoID) -> [URL] {
    images.values.filter { $0.memoID == memoID }.map(\.fileURL)
  }

  public mutating func imageUploaded(_ key: SegmentKey, ref: String) {
    images[key]?.state = .uploaded
    images[key]?.ref = ref
    items[key.memoID]?.lastError = nil
  }

  public mutating func imageFailed(
    _ key: SegmentKey, now: Date, permanent: Bool = false, transient: Bool = false, refusedToken: Bool = false,
    reason: String? = nil
  ) {
    guard var image = images[key] else { return }
    image.attempts += 1
    image.state = failedState(attempts: image.attempts, now: now, permanent: permanent, transient: transient)
    noteStall(key.memoID, image.state, refusedToken: refusedToken)
    images[key] = image
    items[key.memoID]?.lastError = reason
  }

  /// Shutdown, cancellation or the wrong server: not a failure, no backoff.
  public mutating func imageCancelled(_ key: SegmentKey) {
    guard images[key]?.state == .uploading else { return }
    images[key]?.state = .pending
  }

  /// The server has no upload for these references (`unknown`; empty means all of the memo's): those pictures are uploaded again.
  /// Returns `false` when none of the memo's pictures matches, which is a refusal a retry cannot change.
  @discardableResult
  public mutating func imagesExpired(_ memoID: MemoID, unknown: [String]) -> Bool {
    var requeued = false
    for (key, image) in images where key.memoID == memoID {
      guard unknown.isEmpty || image.ref.map(unknown.contains) == true else { continue }
      images[key]?.state = .pending
      images[key]?.ref = nil
      images[key]?.attempts = 0
      requeued = true
    }
    return requeued
  }

  /// Every picture of the memo is up (a memo with none counts).
  private func imagesUploaded(_ memoID: MemoID) -> Bool {
    !images.values.contains { $0.memoID == memoID && $0.state != .uploaded }
  }

  /// Replaces the preset of a queued item. `false` when there is none, or its memo has been completed.
  @discardableResult
  public mutating func setPreset(_ preset: String?, for memoID: MemoID) -> Bool {
    guard items[memoID] != nil, !completedMemos.contains(memoID) else { return false }
    items[memoID]?.preset = preset
    return true
  }

  /// Holds back the `complete` of a take (the card of a spoken reply to a chat): its audio goes up, the memo stays open until
  /// `releaseCompletion(_:)` or a discard. Not saved: after a relaunch the take is completed like any other.
  public mutating func holdCompletion(_ memoID: MemoID) {
    heldCompletions.insert(memoID)
  }

  public mutating func releaseCompletion(_ memoID: MemoID) {
    heldCompletions.remove(memoID)
  }

  /// Lets a withheld item go out.
  public mutating func release(_ memoID: MemoID) {
    withheld.remove(memoID)
  }

  /// Takes an item back out without a trace (its write failed): unlike `discard`, the id may be queued again.
  public mutating func withdrawItem(_ memoID: MemoID) {
    items[memoID] = nil
    withheld.remove(memoID)
  }

  public mutating func createSucceeded(_ memoID: MemoID) {
    guard let item = items[memoID] else { return }
    switch item.kind {
    case .text: forget(memoID)
    case .voice:
      items[memoID]?.create = .uploaded
      items[memoID]?.lastError = nil
    }
  }

  public mutating func createFailed(
    _ memoID: MemoID, now: Date, permanent: Bool = false, transient: Bool = false, refusedToken: Bool = false,
    reason: String? = nil
  ) {
    guard let held = items[memoID] else { return }
    let state = failedState(attempts: held.attempts + 1, now: now, permanent: permanent, transient: transient)
    noteStall(memoID, state, refusedToken: refusedToken)
    guard var item = items[memoID] else { return }
    item.attempts += 1
    item.create = state
    item.lastError = reason
    // A refusal for good means the memo was not made (a 409 can even mean another device's id): nothing of ours to delete.
    if permanent { item.createMayHaveLanded = false }
    items[memoID] = item
  }

  public mutating func createCancelled(_ memoID: MemoID) {
    items[memoID]?.create = .pending
  }

  /// The create found the connection on another server and sent nothing: back to pending with `createMayHaveLanded` as it was
  /// before the dispatch, so a later discard does not queue a `DELETE` for a memo that was never created. (A cancelled create
  /// keeps the flag: its request may have reached the server.)
  public mutating func createBounced(_ memoID: MemoID) {
    guard items[memoID]?.create == .uploading else { return }
    items[memoID]?.create = .pending
    if let before = flagBeforeDispatch.removeValue(forKey: memoID) { items[memoID]?.createMayHaveLanded = before }
  }

  /// Puts every failed or stalled transfer of the memo back to pending with a fresh attempt count. `false` when
  /// there was nothing to retry.
  @discardableResult
  public mutating func retryNow(_ memoID: MemoID) -> Bool {
    var changed = false
    if var item = items[memoID], Self.isRetryable(item.create) {
      item.create = .pending
      item.attempts = 0
      item.lastError = nil
      items[memoID] = item
      changed = true
    }
    items[memoID]?.stalledOnRefusedToken = nil
    for (key, var entry) in entries where key.memoID == memoID && Self.isRetryable(entry.state) {
      entry.state = .pending
      entry.attempts = 0
      entries[key] = entry
      changed = true
    }
    for (key, var image) in images where key.memoID == memoID && Self.isRetryable(image.state) {
      image.state = .pending
      image.attempts = 0
      images[key] = image
      changed = true
    }
    if var memo = memos[memoID], Self.isRetryable(memo.completion) {
      memo.completion = .pending
      memo.attempts = 0
      memos[memoID] = memo
      changed = true
    }
    if var deletion = deletions[memoID], Self.isRetryable(deletion.state) {
      deletion.state = .pending
      deletion.attempts = 0
      deletion.lastError = nil
      deletion.stalledOnRefusedToken = nil
      deletions[memoID] = deletion
      changed = true
    }
    if changed { items[memoID]?.lastError = nil }
    return changed
  }

  /// A connection was saved: what stalled because the server refused the device token is tried again. Every other stall waits for
  /// `retryNow`. `false` when there was none.
  @discardableResult
  public mutating func retryRefusedToken() -> Bool {
    let refusedItems = items.values.filter { $0.stalledOnRefusedToken == true && hasStall($0.memoID) }.map(\.memoID)
    let refusedDeletions = deletions.values.filter { $0.stalledOnRefusedToken == true && $0.state == .stalled }
      .map(\.memoID)
    for memoID in refusedItems + refusedDeletions { retryNow(memoID) }
    return !(refusedItems.isEmpty && refusedDeletions.isEmpty)
  }

  /// Every transfer that is waiting out a backoff becomes due now (the connection came back, the app is in front again).
  /// Stalled transfers stay as they are: only `retryNow` moves those. `false` when nothing was waiting.
  @discardableResult
  public mutating func retryBackedOff() -> Bool {
    var changed = false
    for (id, item) in items where Self.isBackedOff(item.create) {
      items[id]?.create = .pending
      changed = true
    }
    for (key, entry) in entries where Self.isBackedOff(entry.state) {
      entries[key]?.state = .pending
      changed = true
    }
    for (key, image) in images where Self.isBackedOff(image.state) {
      images[key]?.state = .pending
      changed = true
    }
    for (id, memo) in memos where Self.isBackedOff(memo.completion) {
      memos[id]?.completion = .pending
      changed = true
    }
    for (id, deletion) in deletions where Self.isBackedOff(deletion.state) {
      deletions[id]?.state = .pending
      changed = true
    }
    return changed
  }

  /// Whether discarding this memo has to delete it on the server too: a take whose `create` has been sent and not refused
  /// (it may have landed even if the answer was lost, or the app was killed with the request on the wire). A text item, a
  /// take that was never created and an item the server refused leave nothing of ours behind.
  public func needsServerDelete(_ memoID: MemoID) -> Bool {
    guard let item = items[memoID], item.kind == .voice else { return false }
    return item.createMayHaveLanded
  }

  /// Forgets the memo and everything queued for it; returns the segment files that are no longer needed. A segment of a
  /// discarded memo that shows up later (a take still closing) is refused. With `deleteOnServer` the memo's `DELETE` is
  /// queued (withheld until `releaseDeletion`).
  @discardableResult
  public mutating func discard(_ memoID: MemoID, deleteOnServer: Bool = false) -> [URL] {
    let files = entries.values.filter { $0.key.memoID == memoID }.map(\.segment.fileURL) + imageFiles(of: memoID)
    let item = items[memoID]
    forget(memoID)
    discarded.insert(memoID)
    if deleteOnServer {
      deletions[memoID] = OutboxDeletion(
        memoID: memoID, title: item?.title ?? "", queuedAt: item?.queuedAt ?? Date(), serverKey: item?.serverKey)
      withheldDeletions.insert(memoID)
    }
    return files
  }

  /// Lets a queued `DELETE` go out (the discarded take's `create` is no longer on the wire).
  public mutating func releaseDeletion(_ memoID: MemoID) {
    withheldDeletions.remove(memoID)
  }

  /// The memo was discarded in this run (so its leaving the queue is not a completed upload).
  public func wasDiscarded(_ memoID: MemoID) -> Bool { discarded.contains(memoID) }

  public mutating func deleteSucceeded(_ memoID: MemoID) {
    deletions[memoID] = nil
  }

  /// A failed `DELETE` is kept: it backs off, and once it stalls (a refusal the server will repeat, or out of attempts) it
  /// waits in the queue for "retry now" or the user's `abandonDeletion`. It is never dropped silently.
  public mutating func deleteFailed(
    _ memoID: MemoID, now: Date, permanent: Bool = false, transient: Bool = false, refusedToken: Bool = false,
    reason: String? = nil
  ) {
    guard var deletion = deletions[memoID] else { return }
    deletion.attempts += 1
    deletion.state = failedState(attempts: deletion.attempts, now: now, permanent: permanent, transient: transient)
    deletion.stalledOnRefusedToken = deletion.state == .stalled && refusedToken
    deletion.lastError = reason
    deletions[memoID] = deletion
  }

  /// The user gives up on removing the discarded memo from the server.
  public mutating func abandonDeletion(_ memoID: MemoID) {
    deletions[memoID] = nil
    withheldDeletions.remove(memoID)
  }

  public mutating func deleteCancelled(_ memoID: MemoID) {
    deletions[memoID]?.state = .pending
  }

  /// The queue, oldest first, with where each item stands.
  public func queue() -> [OutboxQueueItem] {
    let removals = deletions.values.map { deletion in
      OutboxQueueItem(item: Self.row(of: deletion), status: status(of: deletion), isDeletion: true)
    }
    let rows =
      orderedItems.filter { !emptyRecoveredTakes.contains($0.memoID) }.map {
        OutboxQueueItem(item: $0, status: status(of: $0))
      } + removals
    return rows.sorted { ($0.item.queuedAt, $0.id.uuidString) < ($1.item.queuedAt, $1.id.uuidString) }
  }

  /// A discarded take's pending `DELETE` as the queue row it shows.
  private static func row(of deletion: OutboxDeletion) -> OutboxItem {
    OutboxItem(
      memoID: deletion.memoID, kind: .voice, mode: "", startedAt: deletion.queuedAt, queuedAt: deletion.queuedAt,
      title: deletion.title)
  }

  private func status(of deletion: OutboxDeletion) -> OutboxItemStatus {
    switch deletion.state {
    case .pending, .uploaded: .waiting
    case .uploading: .sending
    case .failed(let retryAt): .failed(retryAt: retryAt, reason: deletion.lastError)
    case .stalled: .failed(retryAt: nil, reason: deletion.lastError)
    }
  }

  private func status(of item: OutboxItem) -> OutboxItemStatus {
    let memo = memos[item.memoID]
    // A take that is still being recorded is a live take whatever its create is doing: Settings must not offer to retry
    // or discard it while the recorder runs.
    // A take whose card still counts down is not handed over yet either.
    if item.kind == .voice, memo == nil || heldCompletions.contains(item.memoID) { return .recording }
    let states =
      [item.create] + entries.values.filter { $0.key.memoID == item.memoID }.map(\.state)
      + images.values.filter { $0.memoID == item.memoID }.map(\.state) + [memo?.completion].compactMap { $0 }
    if states.contains(.stalled) { return .failed(retryAt: nil, reason: item.lastError) }
    let retries = states.compactMap(Self.retryAt)
    if let soonest = retries.min() { return .failed(retryAt: soonest, reason: item.lastError) }
    if states.contains(.uploading) { return .sending }
    return .waiting
  }

  /// A take that was recording when the app died: the segments it has are the take.
  private mutating func recoverUnfinishedTakes() {
    for item in items.values where item.kind == .voice && memos[item.memoID] == nil {
      let indices = Set(entries.keys.filter { $0.memoID == item.memoID }.map(\.index))
      var count = 0
      while indices.contains(count) { count += 1 }
      if count > 0 {
        memos[item.memoID] = OutboxMemo(memoID: item.memoID, segmentCount: count, completion: .pending, attempts: 0)
        recoveredTakes.insert(item.memoID)
      } else {
        emptyRecoveredTakes.insert(item.memoID)
      }
    }
  }

  /// Drops the recovered takes that still hold no segment (the sweep found no file for them): nothing was captured that the
  /// queue can send. Their files, if any, stay on disk and are set aside by the sweep, never deleted.
  @discardableResult
  public mutating func settleEmptyRecoveries() -> [MemoID] {
    let empty = emptyRecoveredTakes.filter { memos[$0] == nil }
    emptyRecoveredTakes = []
    for id in empty {
      items[id] = nil
      images = images.filter { $0.key.memoID != id }
    }
    return Array(empty)
  }

  // MARK: Segments

  /// Returns `false` if (memo, index) is already known, whatever its state, or the memo already completed.
  ///
  /// With `withheld`, the segment is held back from `dispatch` until `release(_:)`: the caller saves the queue first.
  @discardableResult
  public mutating func enqueue(_ segment: ClosedSegment, withheld: Bool = false) -> Bool {
    guard !completedMemos.contains(segment.memoID) else { return false }
    let key = SegmentKey(memoID: segment.memoID, index: segment.index)
    guard entries[key] == nil else { return false }
    entries[key] = OutboxEntry(segment: segment, sequence: nextSequence, state: .pending, attempts: 0)
    nextSequence += 1
    if withheld { withheldSegments.insert(key) }
    return true
  }

  /// Takes in a segment file the saved queue never named (the startup sweep): it fills an index below the take's count, or the
  /// next index after it (the take grows) when the take was recovered after a crash or its `complete` was never handed out:
  /// a stop that gave up on the recorder finished the memo without its tail, and the tail closed just after (a watchdog kill
  /// in between). Once `complete` may have reached the server it holds the memo closed at the old count, and the file stays
  /// out. `false` when the segment does not belong to a take this queue holds or would not fit; the caller quarantines the
  /// file. Held back like any new segment.
  public mutating func adopt(_ segment: ClosedSegment) -> Bool {
    guard items[segment.memoID]?.kind == .voice,
      entries[SegmentKey(memoID: segment.memoID, index: segment.index)] == nil
    else { return false }
    // A take killed in its first segment: index 0 is the take (its create waits for the sweep's save like any new segment).
    if memos[segment.memoID] == nil {
      guard emptyRecoveredTakes.contains(segment.memoID), segment.index == 0, enqueue(segment, withheld: true) else {
        return false
      }
      emptyRecoveredTakes.remove(segment.memoID)
      memos[segment.memoID] = OutboxMemo(memoID: segment.memoID, segmentCount: 1, completion: .pending, attempts: 0)
      recoveredTakes.insert(segment.memoID)
      return true
    }
    guard let memo = memos[segment.memoID] else { return false }
    let completeNotSent = !memo.completeMayHaveLanded
    let grows = segment.index == memo.segmentCount && (recoveredTakes.contains(memo.memoID) || completeNotSent)
    guard segment.index < memo.segmentCount || grows else { return false }
    guard enqueue(segment, withheld: true) else { return false }
    if grows { memos[memo.memoID]?.segmentCount += 1 }
    return true
  }

  /// Lets a withheld segment go out.
  public mutating func release(_ key: SegmentKey) {
    withheldSegments.remove(key)
  }

  /// A take with no segments has nothing to complete and is ignored, as is a memo that is already
  /// queued or already completed (a repeat must not resurrect it without its entries).
  public mutating func finishMemo(_ memoID: MemoID, segmentCount: Int) {
    guard segmentCount > 0, memos[memoID] == nil, !completedMemos.contains(memoID) else { return }
    memos[memoID] = OutboxMemo(memoID: memoID, segmentCount: segmentCount, completion: .pending, attempts: 0)
  }

  /// The server the work belongs to: the one its item was queued for. `nil` when it is bound to none (an item from before the
  /// binding, an uploader that does not know its server, a bare segment queue).
  func boundServer(of work: OutboxWork) -> String? {
    switch work {
    case .create(let item): item.serverKey
    case .upload(let segment): items[segment.memoID]?.serverKey
    case .uploadImage(let image): items[image.memoID]?.serverKey
    case .complete(let memoID, _): items[memoID]?.serverKey
    case .delete(let memoID): deletions[memoID]?.serverKey
    }
  }

  /// Work bound to a server goes out only while that server is the one configured; the rest waits where it is (pending or
  /// backed off, visible in the queue) and is handed out when its server is back. Unbound work goes to any.
  private static func isSendable(boundTo bound: String?, to current: String?) -> Bool {
    bound == nil || bound == current
  }

  /// Hands out due work, oldest first, up to the concurrency cap, and marks it in flight: creates first (nothing else of
  /// that memo can move before its create), then completions, then segments. `serverKey` is the server configured now;
  /// work bound to another one is not handed out.
  public mutating func dispatch(now: Date, inFlight: Int, serverKey: String? = nil) -> [OutboxWork] {
    // swiftlint:disable:previous function_body_length - one sequence, a split for the number alone hides it
    var capacity = policy.maxConcurrentUploads - inFlight
    var work: [OutboxWork] = []
    guard capacity > 0 else { return work }

    for item in orderedItems
    where capacity > 0 && isCreatable(item) && isDue(item.create, now: now)
      && Self.isSendable(boundTo: item.serverKey, to: serverKey)
    {
      items[item.memoID]?.create = .uploading
      flagBeforeDispatch[item.memoID] = item.createMayHaveLanded
      items[item.memoID]?.createMayHaveLanded = true
      var started = item
      started.create = .uploading
      started.createMayHaveLanded = true
      work.append(.create(started))
      capacity -= 1
    }

    for deletion in deletions.values.sorted(by: { $0.memoID.uuidString < $1.memoID.uuidString })
    where capacity > 0 && !withheldDeletions.contains(deletion.memoID) && isDue(deletion.state, now: now)
      && Self.isSendable(boundTo: deletion.serverKey, to: serverKey)
    {
      deletions[deletion.memoID]?.state = .uploading
      work.append(.delete(deletion.memoID))
      capacity -= 1
    }

    // A picture goes up on its own: the create of a typed memo and the complete of a take wait for it.
    for image in images.values.sorted(by: { ($0.memoID.uuidString, $0.index) < ($1.memoID.uuidString, $1.index) })
    where capacity > 0 && !withheldImages.contains(image.key) && isDue(image.state, now: now)
      && Self.isSendable(boundTo: items[image.memoID]?.serverKey, to: serverKey)
    {
      images[image.key]?.state = .uploading
      var started = image
      started.state = .uploading
      work.append(.uploadImage(started))
      capacity -= 1
    }

    // Oldest queued first, as the items above; the id only breaks a tie.
    let completable = memos.values.sorted {
      (items[$0.memoID]?.queuedAt ?? .distantPast, $0.memoID.uuidString)
        < (items[$1.memoID]?.queuedAt ?? .distantPast, $1.memoID.uuidString)
    }
    for memo in completable {
      guard capacity > 0 else { break }
      guard !heldCompletions.contains(memo.memoID), isCreated(memo.memoID), isDue(memo.completion, now: now),
        allSettled(memo), imagesUploaded(memo.memoID),
        Self.isSendable(boundTo: items[memo.memoID]?.serverKey, to: serverKey)
      else { continue }
      memos[memo.memoID]?.completion = .uploading
      completeFlagBeforeDispatch[memo.memoID] = memo.completeMayHaveLanded
      memos[memo.memoID]?.completeMayHaveLanded = true
      work.append(.complete(memo.memoID, segmentCount: memo.segmentCount))
      capacity -= 1
    }

    let due = entries.values.filter {
      isCreated($0.key.memoID) && isDue($0.state, now: now) && !withheldSegments.contains($0.key)
        && Self.isSendable(boundTo: items[$0.key.memoID]?.serverKey, to: serverKey)
    }
    .sorted { $0.sequence < $1.sequence }
    for entry in due.prefix(capacity) {
      entries[entry.key]?.state = .uploading
      work.append(.upload(entry.segment))
    }
    return work
  }

  /// The dispatched work could not be saved, so it was not sent: every transfer still marked in flight goes back to pending,
  /// and a create gets its `createMayHaveLanded` back as it was. The next dispatch hands it out again.
  public mutating func revertDispatch(_ work: [OutboxWork]) {
    for item in work {
      switch item {
      case .create(let sent):
        guard items[sent.memoID]?.create == .uploading else { continue }
        items[sent.memoID]?.create = .pending
        items[sent.memoID]?.createMayHaveLanded = flagBeforeDispatch[sent.memoID] ?? false
        flagBeforeDispatch[sent.memoID] = nil
      case .upload(let segment):
        let key = SegmentKey(memoID: segment.memoID, index: segment.index)
        if entries[key]?.state == .uploading { entries[key]?.state = .pending }
      case .uploadImage(let image):
        if images[image.key]?.state == .uploading { images[image.key]?.state = .pending }
      case .complete(let memoID, _):
        guard memos[memoID]?.completion == .uploading else { continue }
        memos[memoID]?.completion = .pending
        memos[memoID]?.completeMayHaveLanded = completeFlagBeforeDispatch.removeValue(forKey: memoID) ?? false
      case .delete(let memoID):
        if deletions[memoID]?.state == .uploading { deletions[memoID]?.state = .pending }
      }
    }
  }

  public mutating func uploadSucceeded(_ key: SegmentKey) {
    entries[key]?.state = .uploaded
    items[key.memoID]?.lastError = nil
  }

  public mutating func uploadFailed(
    _ key: SegmentKey, now: Date, permanent: Bool = false, transient: Bool = false, refusedToken: Bool = false,
    reason: String? = nil
  ) {
    guard var entry = entries[key] else { return }
    entry.attempts += 1
    entry.state = failedState(attempts: entry.attempts, now: now, permanent: permanent, transient: transient)
    noteStall(key.memoID, entry.state, refusedToken: refusedToken)
    entries[key] = entry
    items[key.memoID]?.lastError = reason
  }

  /// Shutdown or cancellation: not a failure, no backoff.
  public mutating func uploadCancelled(_ key: SegmentKey) {
    entries[key]?.state = .pending
  }

  /// The memo is done on the server: forget it, its segments and its item.
  public mutating func completeSucceeded(_ memoID: MemoID) {
    forget(memoID)
  }

  public mutating func completeFailed(
    _ memoID: MemoID, now: Date, permanent: Bool = false, transient: Bool = false, refusedToken: Bool = false,
    reason: String? = nil
  ) {
    guard var memo = memos[memoID] else { return }
    memo.attempts += 1
    memo.completion = failedState(attempts: memo.attempts, now: now, permanent: permanent, transient: transient)
    noteStall(memoID, memo.completion, refusedToken: refusedToken)
    memos[memoID] = memo
    items[memoID]?.lastError = reason
  }

  /// The server refused `complete` for lack of segments the phone sent: the listed ones that are still held go back to pending
  /// and `complete` waits for them and for a backoff, counted like any failure so that it ends in a stall (a server that keeps
  /// losing them) and not in a loop. Nothing to send again (the index is not one of ours) is the permanent refusal it was.
  public mutating func completeMissingSegments(_ memoID: MemoID, missing: [Int], now: Date, reason: String) {
    guard var memo = memos[memoID] else { return }
    var requeued = false
    for index in missing {
      let key = SegmentKey(memoID: memoID, index: index)
      guard index < memo.segmentCount, entries[key] != nil else { continue }
      entries[key]?.state = .pending
      entries[key]?.attempts = 0
      requeued = true
    }
    memo.attempts += 1
    memo.completion = failedState(attempts: memo.attempts, now: now, permanent: !requeued, transient: false)
    noteStall(memoID, memo.completion, refusedToken: false)
    memos[memoID] = memo
    items[memoID]?.lastError = reason
  }

  public mutating func completeCancelled(_ memoID: MemoID) {
    memos[memoID]?.completion = .pending
  }

  /// The `complete` found the connection on another server and sent nothing: pending again, `completeMayHaveLanded` as it was
  /// (a flag left set would stop the startup sweep from adopting a tail segment into a memo whose `complete` never went out).
  public mutating func completeBounced(_ memoID: MemoID) {
    guard memos[memoID]?.completion == .uploading else { return }
    memos[memoID]?.completion = .pending
    if let before = completeFlagBeforeDispatch.removeValue(forKey: memoID) {
      memos[memoID]?.completeMayHaveLanded = before
    }
  }

  /// The earliest future retry deadline, if any.
  public func nextWake(after now: Date) -> Date? {
    let deadlines =
      entries.values.compactMap { Self.retryAt($0.state) } + memos.values.compactMap { Self.retryAt($0.completion) }
      + items.values.compactMap { Self.retryAt($0.create) } + deletions.values.compactMap { Self.retryAt($0.state) }
      + images.values.compactMap { Self.retryAt($0.state) }
    return deadlines.filter { $0 > now }.min()
  }

  // MARK: Helpers

  private mutating func forget(_ memoID: MemoID) {
    if !completedMemos.contains(memoID) {
      completedMemos.append(memoID)
      completedMemos.removeFirst(max(0, completedMemos.count - Self.completedMemoLimit))
    }
    memos[memoID] = nil
    items[memoID] = nil
    flagBeforeDispatch[memoID] = nil
    withheld.remove(memoID)
    heldCompletions.remove(memoID)
    withheldSegments = withheldSegments.filter { $0.memoID != memoID }
    withheldImages = withheldImages.filter { $0.memoID != memoID }
    entries = entries.filter { $0.key.memoID != memoID }
    images = images.filter { $0.key.memoID != memoID }
  }

  /// Called with a transfer's new state before it is stored: the item stays marked only while every stalled transfer of it was
  /// refused for the token.
  private mutating func noteStall(_ memoID: MemoID, _ state: OutboxState, refusedToken: Bool) {
    guard state == .stalled, let item = items[memoID] else { return }
    let onlyRefused = refusedToken && (!hasStall(memoID) || item.stalledOnRefusedToken == true)
    items[memoID]?.stalledOnRefusedToken = onlyRefused
  }

  private func hasStall(_ memoID: MemoID) -> Bool {
    items[memoID]?.create == .stalled || memos[memoID]?.completion == .stalled
      || entries.values.contains { $0.key.memoID == memoID && $0.state == .stalled }
      || images.values.contains { $0.memoID == memoID && $0.state == .stalled }
  }

  private func failedState(attempts: Int, now: Date, permanent: Bool, transient: Bool) -> OutboxState {
    if permanent || (!transient && attempts >= policy.maxAttempts) { return .stalled }
    return .failed(retryAt: now.addingTimeInterval(policy.delay(forAttempt: attempts)))
  }

  private static func retryAt(_ state: OutboxState) -> Date? {
    guard case .failed(let date) = state else { return nil }
    return date
  }

  private static func isBackedOff(_ state: OutboxState) -> Bool {
    if case .failed = state { true } else { false }
  }

  private static func isRetryable(_ state: OutboxState) -> Bool {
    switch state {
    case .failed, .stalled: true
    case .pending, .uploading, .uploaded: false
    }
  }

  /// A text item is created at once. A take is created once it has something to send (a closed segment, or its end), so
  /// a take that is cancelled before its first segment never reaches the server and leaves no stuck memo behind.
  private func isCreatable(_ item: OutboxItem) -> Bool {
    guard !withheld.contains(item.memoID) else { return false }
    return switch item.kind {
    case .text: imagesUploaded(item.memoID)
    case .voice: memos[item.memoID] != nil || entries.keys.contains { $0.memoID == item.memoID }
    }
  }

  /// A memo without an item has no create to wait for.
  private func isCreated(_ memoID: MemoID) -> Bool {
    items[memoID].map { $0.create == .uploaded } ?? true
  }

  private func isDue(_ state: OutboxState, now: Date) -> Bool {
    switch state {
    case .pending: true
    case .failed(let retryAt): retryAt <= now
    case .uploading, .uploaded, .stalled: false
    }
  }

  /// Every segment is uploaded, or stalled: a stalled one is held back for good, so `complete` goes out without it and the
  /// server's 422 `missing_segments` names it (`completeMissingSegments` then sends it again with a fresh attempt count).
  /// That is the self-heal for a segment refused while the server was restarting; a take whose stalled segment keeps being
  /// refused ends in a stalled `complete`, not in a loop. Anything still pending, backing off or on the wire is waited for.
  private func allSettled(_ memo: OutboxMemo) -> Bool {
    (0..<memo.segmentCount).allSatisfy {
      switch entries[SegmentKey(memoID: memo.memoID, index: $0)]?.state {
      case .uploaded, .stalled: true
      default: false
      }
    }
  }
}
